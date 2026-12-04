-- Apply after PR review; no live prices or coverage are seeded.
create table public.service_prices (
 zone_id uuid not null references public.zones(id),
 service_slug text not null references public.services(slug),
 minutes integer not null check(minutes in (30,60,90,120,180)),
 price_paise integer not null check(price_paise between 1 and 1000000),
 enabled boolean not null default false,
 updated_at timestamptz not null default now(),
 primary key(zone_id,service_slug,minutes)
);
create unique index one_fixed_service_price on public.service_prices(zone_id,service_slug) where service_slug<>'hourly-help' and enabled;
alter table public.service_prices enable row level security;
revoke all on public.service_prices from anon,authenticated;
grant select on public.service_prices to anon,authenticated;
create policy active_tariffs on public.service_prices for select to anon,authenticated using(enabled and exists(select 1 from public.zones z where z.id=zone_id and z.enabled) and exists(select 1 from public.services s where s.slug=service_slug and s.active));
create policy admin_tariff_read on public.service_prices for select to authenticated using((select homehelp_private.current_role())='super_admin');
create policy super_admin_zones on public.zones for select to authenticated using((select homehelp_private.current_role())='super_admin');
alter table public.bookings add column expected_price_paise integer check(expected_price_paise>0);
grant insert(expected_price_paise) on public.bookings to authenticated;
create or replace function public.price_booking() returns trigger language plpgsql security invoker set search_path='' as $$
declare rate integer;
begin
 if cardinality(new.task_slugs)>20 or cardinality(new.task_slugs)<>(select count(distinct x) from unnest(new.task_slugs) x) then raise exception 'Invalid task selection'; end if;
 if exists(select 1 from unnest(new.task_slugs) x where x in ('hourly-help','wardrobe','cabinet','plant-care','car-surface') or not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Select specialised tasks separately'; end if;
 if cardinality(new.task_slugs)>0 and new.service_slug<>'hourly-help' then raise exception 'Multiple tasks require hourly help'; end if;
 if not exists(select 1 from public.zones where id=new.zone_id and enabled) then raise exception 'Area not serviceable'; end if;
 if not exists(select 1 from public.services where slug=new.service_slug and active) then raise exception 'Service unavailable'; end if;
 select price_paise into rate from public.service_prices where zone_id=new.zone_id and service_slug=new.service_slug and minutes=new.minutes and enabled;
 if rate is null then raise exception 'Price not configured for this locality and duration'; end if;
 if new.expected_price_paise is not null and new.expected_price_paise<>rate then raise exception 'Price changed; review your updated quote'; end if;
 if new.starts_at < now()-interval '5 minutes' then raise exception 'Choose a future booking time'; end if;
 new.total_paise:=rate; return new;
end; $$;
revoke execute on function public.price_booking() from public,anon,authenticated;
-- Retain recurring scheduling but use current locality price availability.
create or replace function homehelp_private.repeat_visits() returns integer language plpgsql security invoker set search_path='' as $$
declare b public.bookings%rowtype; next_time timestamptz; n int:=0; inserted int; begin
 for b in select * from public.bookings where mode='recurring' and series_id is null and repeat_enabled and status='completed' and recurrence is not null order by id limit 100 for update skip locked loop
 if not exists(select 1 from public.zones where id=b.zone_id and enabled) or not exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug where p.zone_id=b.zone_id and p.service_slug=b.service_slug and p.minutes=b.minutes and p.enabled and s.active and p.price_paise=b.total_paise) then continue; end if;
 select greatest(b.starts_at,coalesce(max(starts_at),b.starts_at)) into next_time from public.bookings where series_id=b.id;
 next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end;
 while next_time<now()+interval '15 minutes' loop next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end; end loop;
 if next_time<=now()+interval '24 hours' then
 begin
 insert into public.bookings(customer_id,service_slug,zone_id,mode,starts_at,minutes,address,recurrence,request_key,task_slugs,series_id,repeat_enabled,expected_price_paise) values(b.customer_id,b.service_slug,b.zone_id,'scheduled',next_time,b.minutes,b.address,null,gen_random_uuid(),b.task_slugs,b.id,false,b.total_paise) on conflict do nothing;
 get diagnostics inserted=row_count; n:=n+inserted;
 exception when others then raise warning 'Repeat generation skipped for %',b.id;
 end; end if;
 end loop; return n;
end; $$;
revoke all on function homehelp_private.repeat_visits() from public,anon,authenticated;

-- A single privileged transaction validates, publishes and audits tariffs.
create function homehelp_private.set_tariff(p_zone uuid,p_service text,p_minutes integer,p_price integer,p_enabled boolean) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or homehelp_private.current_role()<>'super_admin' then raise exception 'Super admin permission required'; end if;
 perform 1 from public.zones where id=p_zone for update;
 if not found then raise exception 'Locality does not exist'; end if;
 if not exists(select 1 from public.services where slug=p_service and active) then raise exception 'Service unavailable'; end if;
 if p_minutes not in (30,60,90,120,180) or p_price not between 1 and 1000000 or p_enabled is null then raise exception 'Invalid tariff'; end if;
 if p_enabled and p_service<>'hourly-help' then
 update public.service_prices set enabled=false,updated_at=now() where zone_id=p_zone and service_slug=p_service and minutes<>p_minutes and enabled;
 end if;
 insert into public.service_prices(zone_id,service_slug,minutes,price_paise,enabled) values(p_zone,p_service,p_minutes,p_price,p_enabled)
 on conflict(zone_id,service_slug,minutes) do update set price_paise=excluded.price_paise,enabled=excluded.enabled,updated_at=now();
 insert into public.operations_audit(actor,action,target) values(auth.uid(),'set_locality_tariff',p_zone);
end; $$;
revoke all on function homehelp_private.set_tariff(uuid,text,integer,integer,boolean) from public,anon,authenticated;
grant execute on function homehelp_private.set_tariff(uuid,text,integer,integer,boolean) to authenticated;
create function public.homehelp_set_tariff(p_zone uuid,p_service text,p_minutes integer,p_price integer,p_enabled boolean) returns void language sql security invoker set search_path='' as $$ select homehelp_private.set_tariff(p_zone,p_service,p_minutes,p_price,p_enabled) $$;
revoke all on function public.homehelp_set_tariff(uuid,text,integer,integer,boolean) from public,anon,authenticated;
grant execute on function public.homehelp_set_tariff(uuid,text,integer,integer,boolean) to authenticated;
