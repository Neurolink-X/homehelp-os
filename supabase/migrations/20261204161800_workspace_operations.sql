
-- Additive operational workflows. No external identity or payment provider; real verification is manual.
alter table public.worker_applications add column kyc_verified boolean not null default false, add column training_verified boolean not null default false, add column training_passed_at timestamptz, add column kyc_reviewed_at timestamptz, add column training_reviewed_at timestamptz;
create table public.customer_addresses (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) default auth.uid(), label text not null check(length(trim(label)) between 1 and 40), zone_id uuid not null references public.zones(id), address text not null check(length(trim(address)) between 10 and 500), created_at timestamptz not null default now()
);
create index customer_addresses_owner on public.customer_addresses(user_id);
create table public.customer_preferences (
 user_id uuid primary key references auth.users(id) default auth.uid(), preferred_mode text not null default 'instant' check(preferred_mode in ('instant','scheduled','recurring')), preferred_minutes int not null default 60 check(preferred_minutes in (30,60,90,120,180)), default_address_id uuid references public.customer_addresses(id) on delete set null
);
alter table public.customer_addresses enable row level security;
alter table public.customer_preferences enable row level security;
revoke all on public.customer_addresses,public.customer_preferences from anon,authenticated;
grant select on public.customer_addresses,public.customer_preferences to authenticated;
create policy address_owner on public.customer_addresses for select to authenticated using(user_id=(select auth.uid()));
create policy preference_owner on public.customer_preferences for select to authenticated using(user_id=(select auth.uid()));
alter table public.bookings add column repeat_paused_until timestamptz, add column repeat_cursor timestamptz, add column worker_share_bps int check(worker_share_bps between 1 and 10000), add column worker_earning_paise int check(worker_earning_paise>=0);
create table public.professional_pay_rules (
 zone_id uuid not null references public.zones(id), service_slug text not null references public.services(slug), share_bps integer not null check(share_bps between 1 and 10000), enabled boolean not null default false, primary key(zone_id,service_slug)
);
create table public.professional_earnings (
 booking_id uuid primary key references public.bookings(id), worker_id uuid not null references auth.users(id), gross_paise integer not null check(gross_paise>0), share_bps int not null check(share_bps between 1 and 10000), earning_paise integer not null check(earning_paise>=0), created_at timestamptz not null default now()
);
create index professional_earnings_worker on public.professional_earnings(worker_id,created_at);
alter table public.professional_pay_rules enable row level security;
alter table public.professional_earnings enable row level security;
revoke all on public.professional_pay_rules,public.professional_earnings from anon,authenticated;
grant select on public.professional_pay_rules,public.professional_earnings to authenticated;
create policy pay_rules_admin on public.professional_pay_rules for select to authenticated using((select homehelp_private.current_role())='super_admin');
create policy earnings_read on public.professional_earnings for select to authenticated using(worker_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
create function homehelp_private.onboarding_guard() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.status='approved' and (not new.kyc_verified or not new.training_verified or new.training_passed_at is null or cardinality(new.verified_skills)=0) then raise exception 'Identity, training and verified skills are required';end if;
 return new;
end; $$;
revoke all on function homehelp_private.onboarding_guard() from public,anon,authenticated;
create trigger onboarding_guard before insert or update on public.worker_applications for each row execute function homehelp_private.onboarding_guard();
create function homehelp_private.snapshot_earning() returns trigger language plpgsql security invoker set search_path='' as $$
declare share integer;
begin
 if new.status='assigned' and (old.status is distinct from new.status or old.worker_id is distinct from new.worker_id) then
 select share_bps into share from public.professional_pay_rules where zone_id=new.zone_id and service_slug=new.service_slug and enabled;
 if share is null then raise exception 'Professional compensation must be configured before assignment';end if;
 new.worker_share_bps:=share;new.worker_earning_paise:=floor(new.total_paise::numeric*share/10000);
 elsif new.status='requested' then new.worker_share_bps:=null;new.worker_earning_paise:=null;
 end if;return new;
end; $$;
revoke all on function homehelp_private.snapshot_earning() from public,anon,authenticated;
create trigger snapshot_earning before update on public.bookings for each row execute function homehelp_private.snapshot_earning();
create function homehelp_private.post_earning() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.status='completed' and old.status is distinct from new.status and new.worker_id is not null and new.worker_share_bps is not null then
 insert into public.professional_earnings(booking_id,worker_id,gross_paise,share_bps,earning_paise) values(new.id,new.worker_id,new.total_paise,new.worker_share_bps,new.worker_earning_paise) on conflict(booking_id) do nothing;
 end if;return new;
end; $$;
revoke all on function homehelp_private.post_earning() from public,anon,authenticated;
create trigger post_earning after update on public.bookings for each row execute function homehelp_private.post_earning();
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; begin
 for b in select * from public.bookings where status='requested' and starts_at between now()-interval '30 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 candidate:=null;
 select w.user_id into candidate from public.worker_applications w
 where w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; n:=n+1;
 end if; end if;
 end loop; return n;
end; $function$;
create function homehelp_private.workspace(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); actor_role text:=homehelp_private.current_role(); target uuid; zone uuid; parent public.bookings%rowtype; addr public.customer_addresses%rowtype; worker public.worker_applications%rowtype; stamp timestamptz; share int; result jsonb; 
begin
 if uid is null then raise exception 'Authentication required';end if;
 target:=nullif(payload->>'id','')::uuid;
 if action='save_address' then
 zone:=(payload->>'zone_id')::uuid;
 if not exists(select 1 from public.zones where id=zone and enabled) then raise exception 'Choose an active service area';end if;
 if target is null then insert into public.customer_addresses(user_id,label,zone_id,address) values(uid,trim(payload->>'label'),zone,trim(payload->>'address')) returning id into target;
 else update public.customer_addresses set label=trim(payload->>'label'),zone_id=zone,address=trim(payload->>'address') where id=target and user_id=uid;if not found then raise exception 'Address not found';end if;end if;
 elsif action='delete_address' then
 delete from public.customer_addresses where id=target and user_id=uid;if not found then raise exception 'Address not found';end if;
 elsif action='save_preferences' then
 if target is not null and not exists(select 1 from public.customer_addresses where id=target and user_id=uid) then raise exception 'Invalid default address';end if;
 insert into public.customer_preferences(user_id,preferred_mode,preferred_minutes,default_address_id) values(uid,payload->>'mode',(payload->>'minutes')::int,target) on conflict(user_id) do update set preferred_mode=excluded.preferred_mode,preferred_minutes=excluded.preferred_minutes,default_address_id=excluded.default_address_id;
 elsif action='training_quiz' then
 if payload->'answers' is distinct from '[1,0,2,1]'::jsonb then raise exception 'Review safety and privacy training and retry';end if;
 update public.worker_applications set training_passed_at=now() where user_id=uid and status='pending';if not found then raise exception 'Pending professional application required';end if;
 elsif action in ('verify_kyc','verify_training') then
 if actor_role not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if (payload->>'confirmed')::boolean is distinct from true then raise exception 'Manual review confirmation required';end if;
 select * into worker from public.worker_applications where id=target for update;
 if not found or worker.status<>'pending' then raise exception 'Pending application required';end if;
 if action='verify_kyc' then update public.worker_applications set kyc_verified=true,kyc_reviewed_at=now() where id=target;
 else if worker.training_passed_at is null then raise exception 'Training assessment required';end if;update public.worker_applications set training_verified=true,training_reviewed_at=now() where id=target;end if;
 elsif action='set_pay_rule' then
 if actor_role<>'super_admin' then raise exception 'Super admin permission required';end if;
 zone:=(payload->>'zone_id')::uuid;share:=(payload->>'share_bps')::int;
 if not exists(select 1 from public.services where slug=payload->>'service_slug' and active) then raise exception 'Active service required';end if;
 insert into public.professional_pay_rules(zone_id,service_slug,share_bps,enabled) values(zone,payload->>'service_slug',share,(payload->>'enabled')::boolean) on conflict(zone_id,service_slug) do update set share_bps=excluded.share_bps,enabled=excluded.enabled;
 target:=zone;
 elsif action in ('pause_repeat','resume_repeat','skip_repeat') then
 select * into parent from public.bookings where id=target and series_id is null and mode='recurring' and customer_id=uid for update;
 if not found or not parent.repeat_enabled then raise exception 'Active recurring plan required';end if;
 if action='pause_repeat' then
 stamp:=(payload->>'until')::timestamptz;if stamp<=now() or stamp>now()+interval '90 days' then raise exception 'Choose a future date within 90 days';end if;
 update public.bookings set repeat_paused_until=stamp where id=target;
 update public.bookings set status='cancelled',repeat_enabled=false where series_id=target and status in ('requested','assigned') and starts_at between now() and stamp;
 elsif action='resume_repeat' then update public.bookings set repeat_paused_until=null where id=target;
 else
 select min(starts_at) into stamp from public.bookings where series_id=target and starts_at>now() and status in ('requested','assigned');
 if stamp is null then
 select greatest(parent.starts_at,coalesce(parent.repeat_cursor,parent.starts_at),coalesce(max(starts_at),parent.starts_at)) into stamp from public.bookings where series_id=target;
 stamp:=stamp+case when parent.recurrence='daily' then interval '1 day' else interval '7 days' end;
 while stamp<now()+interval '15 minutes' loop stamp:=stamp+case when parent.recurrence='daily' then interval '1 day' else interval '7 days' end;end loop;
 end if;
 update public.bookings set repeat_cursor=greatest(coalesce(repeat_cursor,starts_at),stamp) where id=target;
 update public.bookings set status='cancelled',repeat_enabled=false where series_id=target and starts_at=stamp and status in ('requested','assigned');
 end if;
 elsif action='workforce_summary' then
 if actor_role not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 select coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) into result from (
 select z.id,z.city,z.pincode,z.enabled,
 (select count(*) from public.bookings b where b.zone_id=z.id and b.status='requested') as waiting,
 (select count(*) from public.bookings b where b.zone_id=z.id and b.status='assigned') as assigned,
 (select count(distinct s.worker_id) from public.professional_slots s join public.worker_applications w on w.user_id=s.worker_id where s.zone_id=z.id and s.available_from<=now() and s.available_until>now() and w.status='approved' and w.kyc_verified and w.training_verified) as available_professionals,
 (select count(*) from public.locality_requests r where r.pincode=z.pincode) as coverage_requests
 from public.zones z order by z.city,z.pincode limit 500) q;
 return result;
 else raise exception 'Unknown workspace operation';end if;
 if action in ('verify_kyc','verify_training','set_pay_rule','pause_repeat','resume_repeat','skip_repeat') then insert into public.operations_audit(actor,action,target) values(uid,action,target);end if;
 return jsonb_build_object('ok',true,'id',target);
end; $$;
revoke all on function homehelp_private.workspace(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.workspace(text,jsonb) to authenticated;
create function public.homehelp_workspace(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$ select homehelp_private.workspace(action,payload) $$;
revoke all on function public.homehelp_workspace(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_workspace(text,jsonb) to authenticated;
create or replace function homehelp_private.repeat_visits() returns integer language plpgsql security invoker set search_path='' as $$
declare b public.bookings%rowtype; next_time timestamptz; n int:=0; inserted int; begin
 for b in select * from public.bookings where mode='recurring' and series_id is null and repeat_enabled and status='completed' and recurrence is not null and (repeat_paused_until is null or repeat_paused_until<=now()) order by id limit 100 for update skip locked loop
 if not exists(select 1 from public.zones where id=b.zone_id and enabled) or not exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug where p.zone_id=b.zone_id and p.service_slug=b.service_slug and p.minutes=b.minutes and p.enabled and s.active and p.price_paise=b.total_paise) then continue; end if;
 select greatest(b.starts_at,coalesce(b.repeat_cursor,b.starts_at),coalesce(max(starts_at),b.starts_at)) into next_time from public.bookings where series_id=b.id;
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
