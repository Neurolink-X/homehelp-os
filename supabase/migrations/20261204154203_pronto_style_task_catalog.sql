alter table public.bookings add column task_slugs text[] not null default '{}';
grant insert(task_slugs) on public.bookings to authenticated;
alter table public.bookings drop constraint bookings_minutes_check;
alter table public.bookings add constraint bookings_minutes_check check(minutes between 30 and 480 and minutes%30=0);
insert into public.services(slug,name,category,description) values
('sweep-mop','Sweeping & mopping','Cleaning','Sweep and mop everyday floors.'),('dust-wipe','Dusting & wiping','Cleaning','Wipe reachable surfaces.'),('pack-unpack','Packing or unpacking','Home care','Help pack or unpack household belongings.'),('pre-party','Pre-party express clean','Cleaning','Prepare common areas for guests.'),('after-party','After-party express clean','Cleaning','Tidy up after guests leave.'),('iron-fold','Ironing & folding','Laundry','Iron and fold everyday clothing.'),('fan','Fan cleaning','Cleaning','Clean accessible switched-off fans safely.'),('cabinet','Kitchen cabinet cleaning','Kitchen','Clean accessible cabinets.'),('car-surface','Car surface cleaning','Home care','Wipe accessible car surfaces.') on conflict(slug) do nothing;
update public.services set active=false where slug in ('sweeping','mopping','dusting','folding','ironing','bed-making','organizing','packing','unpacking');
create or replace function public.price_booking() returns trigger language plpgsql security invoker set search_path='' as $$ declare rate integer; begin
if cardinality(new.task_slugs)>20 or cardinality(new.task_slugs)<>(select count(distinct x) from unnest(new.task_slugs) x) then raise exception 'Invalid task selection'; end if;
if exists(select 1 from unnest(new.task_slugs) x where x='hourly-help' or not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Task not available'; end if;
if cardinality(new.task_slugs)>0 and new.service_slug<>'hourly-help' then raise exception 'Multiple tasks require hourly help'; end if;
select hourly_rate_paise into rate from public.services where slug=new.service_slug and active;
if rate is null then raise exception 'Service not yet bookable'; end if;
if not exists(select 1 from public.zones where id=new.zone_id and enabled) then raise exception 'Area not serviceable'; end if;
if new.starts_at < now()-interval '5 minutes' then raise exception 'Choose a future booking time'; end if;
new.total_paise:=ceil(rate::numeric*new.minutes/60); return new; end; $$;
revoke execute on function public.price_booking() from public,anon,authenticated;
