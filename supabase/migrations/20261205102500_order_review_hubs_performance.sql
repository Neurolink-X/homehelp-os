-- Staff order review is distinct from worker acceptance. Default automatic dispatch remains intact.
create table homehelp_private.contact_profiles(user_id uuid primary key references auth.users(id),full_name text not null check(length(trim(full_name)) between 2 and 100),phone text not null check(phone ~ '^[6-9][0-9]{9}booking_id uuid primary key references public.bookings(id),state text not null check(state in ('accepted','waiting','declined')),reason text not null check(length(reason)<=500),actor uuid not null references auth.users(id),updated_at timestamptz not null default now());
create table homehelp_private.hubs(id uuid primary key default gen_random_uuid(),name text not null check(length(trim(name)) between 2 and 100),zone_id uuid not null references public.zones(id),capacity integer not null check(capacity between 1 and 5000),active boolean not null default false,unique(name,zone_id));
create table homehelp_private.hub_members(worker_id uuid primary key references auth.users(id),hub_id uuid not null references homehelp_private.hubs(id),assigned_at timestamptz not null default now());
create table homehelp_private.worker_incentives(id uuid primary key default gen_random_uuid(),worker_id uuid not null references auth.users(id),booking_id uuid not null references public.bookings(id),amount_paise integer not null check(amount_paise between 1 and 1000000),reason text not null check(length(trim(reason)) between 3 and 300),actor uuid not null references auth.users(id),created_at timestamptz not null default now(),unique(booking_id));
alter table homehelp_private.order_reviews enable row level security;
alter table homehelp_private.hubs enable row level security;
alter table homehelp_private.hub_members enable row level security;
alter table homehelp_private.worker_incentives enable row level security;
revoke all on homehelp_private.order_reviews,homehelp_private.hubs,homehelp_private.hub_members,homehelp_private.worker_incentives from public,anon,authenticated;
create index hub_members_hub_idx on homehelp_private.hub_members(hub_id);
create index worker_incentives_worker_idx on homehelp_private.worker_incentives(worker_id,created_at desc);
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; payout integer; begin
 -- Serialize dispatch invocations without blocking a caller; row locks still protect booking updates.
 if not pg_try_advisory_xact_lock(173302,904) then return 0; end if;
 update homehelp_private.booking_offers set state='expired',responded_at=clock_timestamp() where state='pending' and expires_at<=clock_timestamp();
 -- Withdraw offers that no longer satisfy eligibility, including disabled coverage or changes to a shift.
 update homehelp_private.booking_offers o set state='withdrawn',responded_at=clock_timestamp()
 from public.bookings j where j.id=o.booking_id and o.state='pending' and (j.status<>'requested' or not homehelp_private.offer_eligible(j,o.worker_id,greatest(j.starts_at,now())));
 -- Expire unanswered new assignments only; existing assignments are untouched.
 for b in select j.* from public.bookings j
 join lateral (select a.created_at,a.accepted_at from homehelp_private.dispatch_attempts a where a.booking_id=j.id and a.worker_id=j.worker_id order by a.id desc limit 1) attempt on true
 where j.status='assigned' and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='response_timeout' and d.next_retry_at>now()) and attempt.created_at<=now()-case when j.mode='instant' then interval '5 minutes' else interval '15 minutes' end
 and attempt.accepted_at is null
 order by j.starts_at,j.id limit 100 for update of j skip locked loop
 begin
 -- Recheck after acquiring the booking lock. An acceptance can commit while a scan waits.
 if (select a.accepted_at is not null from homehelp_private.dispatch_attempts a where a.booking_id=b.id and a.worker_id=b.worker_id order by a.id desc limit 1) then continue; end if;
 update public.bookings set worker_id=null,status='requested' where id=b.id and status='assigned' and worker_id=b.worker_id;
 if not found then continue; end if;
 insert into public.booking_events(booking_id,event) values(b.id,'assignment_response_timeout');
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='response_timeout';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'response_timeout',SQLSTATE);
 end;
 end loop;
 for b in select j.* from public.bookings j left join homehelp_private.dispatch_scan scan on scan.booking_id=j.id
 where j.status='requested' and not exists(select 1 from homehelp_private.order_reviews r where r.booking_id=j.id and r.state='waiting') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=j.id and o.state='pending') and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='allocation' and d.next_retry_at>now())
 and j.starts_at between now()-interval '30 minutes' and now()+interval '24 hours'
 order by scan.checked_at asc nulls first,j.starts_at,j.id limit 100 for update of j skip locked loop
 insert into homehelp_private.dispatch_scan(booking_id,checked_at) values(b.id,clock_timestamp()) on conflict(booking_id) do update set checked_at=excluded.checked_at;
 begin
 candidate:=null; chosen_distance:=null;
 select w.user_id, case when base.zone_id=b.zone_id then 0 else route.metres end into candidate, chosen_distance
 from public.worker_applications w
 left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id
 left join homehelp_private.locality_distances route on route.zone_a=least(base.zone_id,b.zone_id) and route.zone_b=greatest(base.zone_id,b.zone_id) and base.zone_id is not null
 where homehelp_private.offer_eligible(b,w.user_id,greatest(b.starts_at,now())) and not exists(select 1 from homehelp_private.booking_offers o where o.worker_id=w.user_id and o.state='pending') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=w.user_id and o.starts_at=b.starts_at and o.state in ('declined','expired')) and not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id)
 and (base.zone_id is null or base.zone_id=b.zone_id or (route.metres is not null and route.metres<=base.max_metres))
 and w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (case when base.zone_id=b.zone_id then 0 when route.metres is not null then 1 else 2 end), route.metres asc nulls last, (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')))) then
 select floor(b.total_paise::numeric*share_bps/10000)::int into payout from public.professional_pay_rules where zone_id=b.zone_id and service_slug=b.service_slug and enabled;
 if payout is not null then
 insert into homehelp_private.booking_offers(booking_id,worker_id,starts_at,expires_at,earning_paise,distance_metres,method) values(b.id,candidate,b.starts_at,clock_timestamp()+interval '2 minutes',payout,chosen_distance,case when chosen_distance=0 then 'same_pin' when chosen_distance is not null then 'configured_distance' else 'declared_service_zone' end) on conflict do nothing;
 if found then n:=n+1;end if;
 end if;
 end if; end if;
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='allocation';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'allocation',SQLSTATE);
 end;
 end loop;
 delete from homehelp_private.dispatch_scan scan using public.bookings j where j.id=scan.booking_id and j.status<>'requested';
 return n;
end; $function$;

create function homehelp_private.operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; worker uuid; hub uuid; z uuid; b public.bookings%rowtype; h homehelp_private.hubs%rowtype; state text; reason text; nm text; amount int; cap int; off int; q text; result jsonb; candidate homehelp_private.booking_offers%rowtype; pay integer; st timestamptz;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='my_contact' then
  select jsonb_build_object('full_name',coalesce(p.full_name,w.full_name,''),'phone',coalesce(p.phone,w.phone,''),'address',coalesce(p.address,'')) into result from auth.users u left join homehelp_private.contact_profiles p on p.user_id=u.id left join public.worker_applications w on w.user_id=u.id where u.id=uid;return coalesce(result,'{}'::jsonb);
 elsif action='save_contact' then
  if coalesce(length(trim(payload->>'full_name')),0) not between 2 and 100 or coalesce(payload->>'phone','') !~ '^[6-9][0-9]{9}
  if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Approved professional required';end if;
  select jsonb_build_object('completed',(select count(*) from public.bookings where worker_id=uid and status='completed'),'accepted',(select count(*) from homehelp_private.booking_offers where worker_id=uid and state='accepted'),'rating',(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'reviews',(select count(*) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'incentives_paise',(select coalesce(sum(amount_paise),0) from homehelp_private.worker_incentives where worker_id=uid),'hub',(select jsonb_build_object('name',h.name,'city',z.city,'pincode',z.pincode,'active',h.active) from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id join public.zones z on z.id=h.zone_id where m.worker_id=uid),'incentives',coalesce((select jsonb_agg(to_jsonb(i)) from (select booking_id,amount_paise,reason,created_at from homehelp_private.worker_incentives where worker_id=uid order by created_at desc limit 25)i),'[]'::jsonb)) into result;return result;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));q:=left(trim(coalesce(payload->>'query','')),100);
 if action='orders' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select b.id,b.customer_id,u.email,coalesce(p.phone,nullif(u.phone,'')) as phone,coalesce(p.full_name,nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name','')) as customer_name,b.address,b.service_slug,b.minutes,b.status,b.starts_at,b.created_at,b.total_paise,b.worker_id,w.full_name as worker_name,z.city,z.pincode,coalesce(r.state,'automatic') as review_state,coalesce(r.reason,'') as review_reason,case when b.status='assigned' then coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true) else false end as worker_accepted from public.bookings b join auth.users u on u.id=b.customer_id left join homehelp_private.contact_profiles p on p.user_id=u.id join public.zones z on z.id=b.zone_id left join public.worker_applications w on w.user_id=b.worker_id left join homehelp_private.order_reviews r on r.booking_id=b.id where (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||b.id::text||' '||z.city||' '||z.pincode))>0) and (coalesce(payload->>'status','')='' or b.status=payload->>'status') order by b.created_at desc,b.id limit 25 offset off)x;return result;
 elsif action='review_order' then
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if state is null or state not in ('accepted','waiting','declined') or length(reason)>500 or (state<>'accepted' and length(reason)<3) then raise exception 'Choose valid action and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' then raise exception 'Only an unassigned request can be reviewed';end if;
  insert into homehelp_private.order_reviews values(target,state,reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  if state in ('waiting','declined') then update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=target and o.state='pending';end if;
  if state='declined' then update public.bookings set status='cancelled' where id=target;end if;
  if state='accepted' then delete from homehelp_private.dispatch_scan where booking_id=target;end if;
  insert into public.booking_events(booking_id,event,actor) values(target,'ops_'||state,uid);
 elsif action='eligible_workers' then
  target:=(payload->>'id')::uuid;
  select * into b from public.bookings where id=target and status='requested';
  if not found then raise exception 'Unassigned request required';end if;
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.phone,w.city from public.worker_applications w where homehelp_private.offer_eligible(b,w.user_id,greatest(b.starts_at,now())) and not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id) and not exists(select 1 from homehelp_private.booking_offers o where o.worker_id=w.user_id and o.state='pending' and o.booking_id<>b.id and o.expires_at>now()) and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=w.user_id and o.starts_at=b.starts_at and o.state in ('declined','expired')) order by w.created_at,w.user_id limit 50)x;return result;
 elsif action='staff_assign' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'id')::uuid;worker:=(payload->>'worker_id')::uuid;reason:=trim(coalesce(payload->>'reason',''));
  if coalesce((payload->>'consent_confirmed')::boolean,false) is not true or length(reason) not between 3 and 500 then raise exception 'Record actual worker consent and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' or b.starts_at<now()-interval '30 minutes' or b.starts_at>now()+interval '24 hours' then raise exception 'Request is not in the allocation window';end if;
  perform 1 from public.worker_applications where user_id=worker for update;
  if not found then raise exception 'Professional not found';end if;
  st:=greatest(b.starts_at,now());
  if not homehelp_private.offer_eligible(b,worker,st) or exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=worker) or exists(select 1 from homehelp_private.booking_offers o where o.worker_id=worker and o.state='pending' and o.booking_id<>b.id and o.expires_at>now()) or exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=worker and o.starts_at=b.starts_at and o.state in ('declined','expired')) then raise exception 'Worker no longer eligible; refresh candidates';end if;
  select floor(b.total_paise::numeric*share_bps/10000)::int into pay from public.professional_pay_rules where zone_id=b.zone_id and service_slug=b.service_slug and enabled for share;
  if pay is null then raise exception 'Compensation not configured';end if;
  select * into candidate from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=worker and o.state='pending' and o.expires_at>now() for update;
  if found and candidate.earning_paise is distinct from pay then raise exception 'Compensation changed; refresh offers';end if;
  update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=b.id and o.state='pending' and (candidate.id is null or o.id<>candidate.id);
  if candidate.id is not null then update homehelp_private.booking_offers o set state='accepted',responded_at=now() where o.id=candidate.id;
  else
   update homehelp_private.booking_offers o set state='expired',responded_at=now() where o.worker_id=worker and o.state='pending' and o.expires_at<=now();
   insert into homehelp_private.booking_offers(booking_id,worker_id,starts_at,expires_at,earning_paise,distance_metres,method,state,responded_at) values(b.id,worker,b.starts_at,now()+interval '2 minutes',pay,null,'declared_service_zone','accepted',now());
  end if;
  insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method,accepted_at) values(b.id,worker,candidate.distance_metres,coalesce(candidate.method,'declared_service_zone'),clock_timestamp());
  insert into homehelp_private.order_reviews values(target,'accepted',reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  update public.bookings set worker_id=worker,status='assigned',starts_at=st where id=b.id;
  insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_accepted',uid),(b.id,'staff_assigned',uid);
  insert into homehelp_private.staff_visit_log(booking_id,actor,action,reason) values(b.id,uid,'assign',reason);
 elsif action='staff_visit' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if length(reason) not between 3 and 500 or coalesce((payload->>'consent_confirmed')::boolean,false) is not true then raise exception 'Confirm the real visit update and enter reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.worker_id is null then raise exception 'Assigned visit required';end if;
  if state='release' and b.status='assigned' then
   update public.bookings set status='requested',worker_id=null where id=b.id;
   update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=b.id and o.worker_id=b.worker_id and o.state='accepted';
   delete from homehelp_private.dispatch_scan where booking_id=b.id;
  elsif (b.status='assigned' and state='en_route') or (b.status='en_route' and state='in_progress') or (b.status='in_progress' and state='completed') then
   update public.bookings set status=state where id=b.id;
  else raise exception 'Invalid visit transition';end if;
  insert into public.booking_events(booking_id,event,actor) values(b.id,'staff_'||state,uid);
  insert into homehelp_private.staff_visit_log(booking_id,actor,action,reason) values(b.id,uid,state,reason);
 elsif action='professional_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select w.id,w.user_id,w.full_name,u.email,coalesce(p.phone,w.phone) as phone,p.address,w.city,w.status,w.created_at,w.verified_skills from public.worker_applications w join auth.users u on u.id=w.user_id left join homehelp_private.contact_profiles p on p.user_id=w.user_id where q='' or position(lower(q) in lower(w.full_name||' '||coalesce(u.email,'')||' '||coalesce(p.phone,w.phone,'')))>0 order by w.created_at desc,w.id limit 25 offset off)x;return result;
 elsif action='customer_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select u.id,u.email,coalesce(p.phone,nullif(u.phone,'')) as phone,coalesce(p.full_name,nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name','')) as full_name,coalesce(p.address,(select ca.address from public.customer_addresses ca where ca.user_id=u.id order by ca.created_at desc limit 1),(select bb.address from public.bookings bb where bb.customer_id=u.id order by bb.created_at desc limit 1)) as address,u.created_at,u.email_confirmed_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u left join homehelp_private.contact_profiles p on p.user_id=u.id where coalesce(u.raw_app_meta_data->>'role','customer')='customer' and (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||u.id::text))>0) order by u.created_at desc,u.id limit 25 offset off)x;return result;
 elsif action='customer_details' then
  target:=(payload->>'id')::uuid;
  if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','customer')='customer') then raise exception 'Customer not found';end if;
  select jsonb_build_object('addresses',coalesce((select jsonb_agg(to_jsonb(a)) from (select label,address from public.customer_addresses where user_id=target limit 25)a),'[]'::jsonb),'bookings',coalesce((select jsonb_agg(to_jsonb(b)) from (select id,service_slug,status,starts_at,total_paise from public.bookings where customer_id=target order by created_at desc limit 25)b),'[]'::jsonb)) into result;return result;
 elsif action='hubs' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select h.id,h.name,h.zone_id,h.capacity,h.active,z.city,z.pincode,(select count(*) from homehelp_private.hub_members m where m.hub_id=h.id) as members from homehelp_private.hubs h join public.zones z on z.id=h.zone_id order by z.city,h.name limit 100)x;return result;
 elsif action='save_hub' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  nm:=trim(payload->>'name');z:=(payload->>'zone_id')::uuid;cap:=(payload->>'capacity')::int;
  if coalesce(length(nm),0) not between 2 and 100 or cap is null or cap not between 1 and 5000 or not exists(select 1 from public.zones where id=z) then raise exception 'Invalid hub';end if;
  select * into h from homehelp_private.hubs where name=nm and zone_id=z for update;
  if found and (select count(*) from homehelp_private.hub_members where hub_id=h.id)>cap then raise exception 'Capacity below existing membership';end if;
  insert into homehelp_private.hubs(name,zone_id,capacity,active) values(nm,z,cap,coalesce((payload->>'active')::boolean,false)) on conflict(name,zone_id) do update set capacity=excluded.capacity,active=excluded.active returning id into target;
 elsif action='assign_hub' then
  worker:=(payload->>'worker_id')::uuid;hub:=(payload->>'hub_id')::uuid;target:=worker;
  if not exists(select 1 from public.worker_applications where user_id=worker and status='approved' for update) then raise exception 'Approved professional required';end if;
  if hub is null then delete from homehelp_private.hub_members where worker_id=worker;
  else
   select * into h from homehelp_private.hubs where id=hub for update;
   if not found or not h.active then raise exception 'Active hub required';end if;
   if not exists(select 1 from public.worker_applications w join public.zones z on lower(trim(w.city))=lower(trim(z.city)) where w.user_id=worker and z.id=h.zone_id) then raise exception 'Worker and hub cities must match';end if;
   if (select count(*) from homehelp_private.hub_members where hub_id=hub and worker_id<>worker)>=h.capacity then raise exception 'Hub capacity reached';end if;
   insert into homehelp_private.hub_members(worker_id,hub_id) values(worker,hub) on conflict(worker_id) do update set hub_id=excluded.hub_id,assigned_at=now();
  end if;
 elsif action='performance' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,(select h.name from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id where m.worker_id=w.user_id) as hub_name,(select count(*) from public.bookings b where b.worker_id=w.user_id and b.status='completed') as completed,(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=w.user_id and b.status='completed') as rating,(select coalesce(sum(i.amount_paise),0) from homehelp_private.worker_incentives i where i.worker_id=w.user_id) as incentives_paise from public.worker_applications w where w.status='approved' and (q='' or position(lower(q) in lower(w.full_name||' '||w.city))>0) order by w.created_at desc,w.user_id limit 25 offset off)x;return result;
 elsif action='award_incentive' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'booking_id')::uuid;amount:=(payload->>'amount_paise')::int;reason:=trim(payload->>'reason');
  select * into b from public.bookings where id=target and status='completed' for update;
  if not found or b.worker_id is null or amount is null or amount not between 1 and 1000000 or coalesce(length(reason),0) not between 3 and 300 then raise exception 'Completed visit and valid incentive required';end if;
  insert into homehelp_private.worker_incentives(worker_id,booking_id,amount_paise,reason,actor) values(b.worker_id,target,amount,reason,uid);
 else raise exception 'Unknown operations action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'ops_plus_'||action,target);return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.operations_plus(text,jsonb) to authenticated;
create function public.homehelp_operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.operations_plus(action,payload)$$;
revoke all on function public.homehelp_operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_operations_plus(text,jsonb) to authenticated;

create or replace function homehelp_private.booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; result jsonb; zone uuid; metres_value int; w public.worker_applications%rowtype;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='customer' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at desc),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.mode,b.total_paise,z.city,z.pincode,
   case when b.status='requested' and exists(select 1 from homehelp_private.order_reviews r where r.booking_id=b.id and r.state='waiting') then 'ops_waiting' when b.status='requested' and exists(select 1 from homehelp_private.order_reviews r where r.booking_id=b.id and r.state='accepted') then 'ops_accepted' when b.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else b.status end as status
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1)a on true
   where b.customer_id=uid order by b.created_at desc limit 100)q;return result;
 elsif action in ('worker','location','save_location') then
  select * into w from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified;
  if not found then raise exception 'Verified professional required';end if;
  if action='save_location' then
   perform 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified for update;
   if not found then raise exception 'Verified professional required';end if;
   zone:=(payload->>'zone_id')::uuid;metres_value:=(payload->>'max_metres')::int;
   if zone is null or metres_value is null or metres_value not between 100 and 50000 or not exists(select 1 from public.zones where id=zone and enabled) then raise exception 'Choose an active work area and valid travel preference';end if;
   insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(uid,zone,metres_value) on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
   return '{"ok":true}'::jsonb;
  elsif action='location' then
   select to_jsonb(q) into result from (select b.zone_id,b.max_metres,z.city,z.pincode from homehelp_private.worker_base_zones b join public.zones z on z.id=b.zone_id where b.worker_id=uid)q;return coalesce(result,'{}'::jsonb);
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.status,b.task_slugs,z.city,z.pincode,b.worker_earning_paise,
   coalesce(a.accepted,true) as accepted,
   case when b.status in ('en_route','in_progress') or (b.status='assigned' and coalesce(a.accepted,true)) then b.address else null end as address
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=uid order by d.id desc limit 1)a on true
   where b.worker_id=uid and b.status in ('assigned','en_route','in_progress','completed') order by case when b.status='completed' then 1 else 0 end,b.starts_at desc limit 100)q;return result;
 elsif action='admin' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  select jsonb_build_object(
   'requested',(select count(*) from public.bookings where status='requested'),
   'pending_offers',(select count(*) from homehelp_private.booking_offers where state='pending' and expires_at>now()),
   'confirmed',(select count(*) from public.bookings b where b.status='assigned' and coalesce((select accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true)),
   'in_progress',(select count(*) from public.bookings where status in ('en_route','in_progress')),
   'declined_today',(select count(*) from homehelp_private.booking_offers where state='declined' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'expired_today',(select count(*) from homehelp_private.booking_offers where state='expired' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'offers',coalesce((select jsonb_agg(to_jsonb(q) order by q.created_at desc) from (select o.id,o.booking_id,o.state,o.created_at,o.responded_at,o.expires_at,b.service_slug,b.status as booking_status,z.city,z.pincode,w.full_name,o.method,o.distance_metres from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 50)q),'[]'::jsonb)) into result;return result;
 else raise exception 'Unknown booking sync action';end if;
end;$$;
),address text not null check(length(trim(address)) between 10 and 500),updated_at timestamptz not null default now());
alter table homehelp_private.contact_profiles enable row level security;
revoke all on homehelp_private.contact_profiles from public,anon,authenticated;
create table homehelp_private.staff_visit_log(id bigint generated always as identity primary key,booking_id uuid not null references public.bookings(id),actor uuid not null references auth.users(id),action text not null,reason text not null check(length(reason) between 3 and 500),created_at timestamptz not null default now());
alter table homehelp_private.staff_visit_log enable row level security;
revoke all on homehelp_private.staff_visit_log from public,anon,authenticated;
create table homehelp_private.order_reviews(booking_id uuid primary key references public.bookings(id),state text not null check(state in ('accepted','waiting','declined')),reason text not null check(length(reason)<=500),actor uuid not null references auth.users(id),updated_at timestamptz not null default now());
create table homehelp_private.hubs(id uuid primary key default gen_random_uuid(),name text not null check(length(trim(name)) between 2 and 100),zone_id uuid not null references public.zones(id),capacity integer not null check(capacity between 1 and 5000),active boolean not null default false,unique(name,zone_id));
create table homehelp_private.hub_members(worker_id uuid primary key references auth.users(id),hub_id uuid not null references homehelp_private.hubs(id),assigned_at timestamptz not null default now());
create table homehelp_private.worker_incentives(id uuid primary key default gen_random_uuid(),worker_id uuid not null references auth.users(id),booking_id uuid not null references public.bookings(id),amount_paise integer not null check(amount_paise between 1 and 1000000),reason text not null check(length(trim(reason)) between 3 and 300),actor uuid not null references auth.users(id),created_at timestamptz not null default now(),unique(booking_id));
alter table homehelp_private.order_reviews enable row level security;
alter table homehelp_private.hubs enable row level security;
alter table homehelp_private.hub_members enable row level security;
alter table homehelp_private.worker_incentives enable row level security;
revoke all on homehelp_private.order_reviews,homehelp_private.hubs,homehelp_private.hub_members,homehelp_private.worker_incentives from public,anon,authenticated;
create index hub_members_hub_idx on homehelp_private.hub_members(hub_id);
create index worker_incentives_worker_idx on homehelp_private.worker_incentives(worker_id,created_at desc);
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; payout integer; begin
 -- Serialize dispatch invocations without blocking a caller; row locks still protect booking updates.
 if not pg_try_advisory_xact_lock(173302,904) then return 0; end if;
 update homehelp_private.booking_offers set state='expired',responded_at=clock_timestamp() where state='pending' and expires_at<=clock_timestamp();
 -- Withdraw offers that no longer satisfy eligibility, including disabled coverage or changes to a shift.
 update homehelp_private.booking_offers o set state='withdrawn',responded_at=clock_timestamp()
 from public.bookings j where j.id=o.booking_id and o.state='pending' and (j.status<>'requested' or not homehelp_private.offer_eligible(j,o.worker_id,greatest(j.starts_at,now())));
 -- Expire unanswered new assignments only; existing assignments are untouched.
 for b in select j.* from public.bookings j
 join lateral (select a.created_at,a.accepted_at from homehelp_private.dispatch_attempts a where a.booking_id=j.id and a.worker_id=j.worker_id order by a.id desc limit 1) attempt on true
 where j.status='assigned' and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='response_timeout' and d.next_retry_at>now()) and attempt.created_at<=now()-case when j.mode='instant' then interval '5 minutes' else interval '15 minutes' end
 and attempt.accepted_at is null
 order by j.starts_at,j.id limit 100 for update of j skip locked loop
 begin
 -- Recheck after acquiring the booking lock. An acceptance can commit while a scan waits.
 if (select a.accepted_at is not null from homehelp_private.dispatch_attempts a where a.booking_id=b.id and a.worker_id=b.worker_id order by a.id desc limit 1) then continue; end if;
 update public.bookings set worker_id=null,status='requested' where id=b.id and status='assigned' and worker_id=b.worker_id;
 if not found then continue; end if;
 insert into public.booking_events(booking_id,event) values(b.id,'assignment_response_timeout');
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='response_timeout';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'response_timeout',SQLSTATE);
 end;
 end loop;
 for b in select j.* from public.bookings j left join homehelp_private.dispatch_scan scan on scan.booking_id=j.id
 where j.status='requested' and not exists(select 1 from homehelp_private.order_reviews r where r.booking_id=j.id and r.state='waiting') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=j.id and o.state='pending') and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='allocation' and d.next_retry_at>now())
 and j.starts_at between now()-interval '30 minutes' and now()+interval '24 hours'
 order by scan.checked_at asc nulls first,j.starts_at,j.id limit 100 for update of j skip locked loop
 insert into homehelp_private.dispatch_scan(booking_id,checked_at) values(b.id,clock_timestamp()) on conflict(booking_id) do update set checked_at=excluded.checked_at;
 begin
 candidate:=null; chosen_distance:=null;
 select w.user_id, case when base.zone_id=b.zone_id then 0 else route.metres end into candidate, chosen_distance
 from public.worker_applications w
 left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id
 left join homehelp_private.locality_distances route on route.zone_a=least(base.zone_id,b.zone_id) and route.zone_b=greatest(base.zone_id,b.zone_id) and base.zone_id is not null
 where homehelp_private.offer_eligible(b,w.user_id,greatest(b.starts_at,now())) and not exists(select 1 from homehelp_private.booking_offers o where o.worker_id=w.user_id and o.state='pending') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=w.user_id and o.starts_at=b.starts_at and o.state in ('declined','expired')) and not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id)
 and (base.zone_id is null or base.zone_id=b.zone_id or (route.metres is not null and route.metres<=base.max_metres))
 and w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (case when base.zone_id=b.zone_id then 0 when route.metres is not null then 1 else 2 end), route.metres asc nulls last, (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')))) then
 select floor(b.total_paise::numeric*share_bps/10000)::int into payout from public.professional_pay_rules where zone_id=b.zone_id and service_slug=b.service_slug and enabled;
 if payout is not null then
 insert into homehelp_private.booking_offers(booking_id,worker_id,starts_at,expires_at,earning_paise,distance_metres,method) values(b.id,candidate,b.starts_at,clock_timestamp()+interval '2 minutes',payout,chosen_distance,case when chosen_distance=0 then 'same_pin' when chosen_distance is not null then 'configured_distance' else 'declared_service_zone' end) on conflict do nothing;
 if found then n:=n+1;end if;
 end if;
 end if; end if;
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='allocation';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'allocation',SQLSTATE);
 end;
 end loop;
 delete from homehelp_private.dispatch_scan scan using public.bookings j where j.id=scan.booking_id and j.status<>'requested';
 return n;
end; $function$;

create function homehelp_private.operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; worker uuid; hub uuid; z uuid; b public.bookings%rowtype; h homehelp_private.hubs%rowtype; state text; reason text; nm text; amount int; cap int; off int; q text; result jsonb;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='my_summary' then
  if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Approved professional required';end if;
  select jsonb_build_object('completed',(select count(*) from public.bookings where worker_id=uid and status='completed'),'accepted',(select count(*) from homehelp_private.booking_offers where worker_id=uid and state='accepted'),'rating',(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'reviews',(select count(*) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'incentives_paise',(select coalesce(sum(amount_paise),0) from homehelp_private.worker_incentives where worker_id=uid),'hub',(select jsonb_build_object('name',h.name,'city',z.city,'pincode',z.pincode,'active',h.active) from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id join public.zones z on z.id=h.zone_id where m.worker_id=uid),'incentives',coalesce((select jsonb_agg(to_jsonb(i)) from (select booking_id,amount_paise,reason,created_at from homehelp_private.worker_incentives where worker_id=uid order by created_at desc limit 25)i),'[]'::jsonb)) into result;return result;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));q:=left(trim(coalesce(payload->>'query','')),100);
 if action='orders' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select b.id,b.customer_id,u.email,u.phone,b.address,b.service_slug,b.minutes,b.status,b.starts_at,b.created_at,b.total_paise,b.worker_id,w.full_name as worker_name,z.city,z.pincode,coalesce(r.state,'automatic') as review_state,coalesce(r.reason,'') as review_reason,case when b.status='assigned' then coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true) else false end as worker_accepted from public.bookings b join auth.users u on u.id=b.customer_id join public.zones z on z.id=b.zone_id left join public.worker_applications w on w.user_id=b.worker_id left join homehelp_private.order_reviews r on r.booking_id=b.id where (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||b.id::text||' '||z.city||' '||z.pincode))>0) and (coalesce(payload->>'status','')='' or b.status=payload->>'status') order by b.created_at desc,b.id limit 25 offset off)x;return result;
 elsif action='review_order' then
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if state is null or state not in ('accepted','waiting','declined') or length(reason)>500 or (state<>'accepted' and length(reason)<3) then raise exception 'Choose valid action and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' then raise exception 'Only an unassigned request can be reviewed';end if;
  insert into homehelp_private.order_reviews values(target,state,reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  if state in ('waiting','declined') then update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=target and o.state='pending';end if;
  if state='declined' then update public.bookings set status='cancelled' where id=target;end if;
  if state='accepted' then delete from homehelp_private.dispatch_scan where booking_id=target;end if;
  insert into public.booking_events(booking_id,event,actor) values(target,'ops_'||state,uid);
 elsif action='customer_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select u.id,u.email,u.phone,u.created_at,u.email_confirmed_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u where coalesce(u.raw_app_meta_data->>'role','customer')='customer' and (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||u.id::text))>0) order by u.created_at desc,u.id limit 25 offset off)x;return result;
 elsif action='customer_details' then
  target:=(payload->>'id')::uuid;
  if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','customer')='customer') then raise exception 'Customer not found';end if;
  select jsonb_build_object('addresses',coalesce((select jsonb_agg(to_jsonb(a)) from (select label,address from public.customer_addresses where user_id=target limit 25)a),'[]'::jsonb),'bookings',coalesce((select jsonb_agg(to_jsonb(b)) from (select id,service_slug,status,starts_at,total_paise from public.bookings where customer_id=target order by created_at desc limit 25)b),'[]'::jsonb)) into result;return result;
 elsif action='hubs' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select h.id,h.name,h.zone_id,h.capacity,h.active,z.city,z.pincode,(select count(*) from homehelp_private.hub_members m where m.hub_id=h.id) as members from homehelp_private.hubs h join public.zones z on z.id=h.zone_id order by z.city,h.name limit 100)x;return result;
 elsif action='save_hub' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  nm:=trim(payload->>'name');z:=(payload->>'zone_id')::uuid;cap:=(payload->>'capacity')::int;
  if coalesce(length(nm),0) not between 2 and 100 or cap is null or cap not between 1 and 5000 or not exists(select 1 from public.zones where id=z) then raise exception 'Invalid hub';end if;
  select * into h from homehelp_private.hubs where name=nm and zone_id=z for update;
  if found and (select count(*) from homehelp_private.hub_members where hub_id=h.id)>cap then raise exception 'Capacity below existing membership';end if;
  insert into homehelp_private.hubs(name,zone_id,capacity,active) values(nm,z,cap,coalesce((payload->>'active')::boolean,false)) on conflict(name,zone_id) do update set capacity=excluded.capacity,active=excluded.active returning id into target;
 elsif action='assign_hub' then
  worker:=(payload->>'worker_id')::uuid;hub:=(payload->>'hub_id')::uuid;target:=worker;
  if not exists(select 1 from public.worker_applications where user_id=worker and status='approved' for update) then raise exception 'Approved professional required';end if;
  if hub is null then delete from homehelp_private.hub_members where worker_id=worker;
  else
   select * into h from homehelp_private.hubs where id=hub for update;
   if not found or not h.active then raise exception 'Active hub required';end if;
   if not exists(select 1 from public.worker_applications w join public.zones z on lower(trim(w.city))=lower(trim(z.city)) where w.user_id=worker and z.id=h.zone_id) then raise exception 'Worker and hub cities must match';end if;
   if (select count(*) from homehelp_private.hub_members where hub_id=hub and worker_id<>worker)>=h.capacity then raise exception 'Hub capacity reached';end if;
   insert into homehelp_private.hub_members(worker_id,hub_id) values(worker,hub) on conflict(worker_id) do update set hub_id=excluded.hub_id,assigned_at=now();
  end if;
 elsif action='performance' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,(select h.name from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id where m.worker_id=w.user_id) as hub_name,(select count(*) from public.bookings b where b.worker_id=w.user_id and b.status='completed') as completed,(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=w.user_id and b.status='completed') as rating,(select coalesce(sum(i.amount_paise),0) from homehelp_private.worker_incentives i where i.worker_id=w.user_id) as incentives_paise from public.worker_applications w where w.status='approved' and (q='' or position(lower(q) in lower(w.full_name||' '||w.city))>0) order by w.created_at desc,w.user_id limit 25 offset off)x;return result;
 elsif action='award_incentive' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'booking_id')::uuid;amount:=(payload->>'amount_paise')::int;reason:=trim(payload->>'reason');
  select * into b from public.bookings where id=target and status='completed' for update;
  if not found or b.worker_id is null or amount is null or amount not between 1 and 1000000 or coalesce(length(reason),0) not between 3 and 300 then raise exception 'Completed visit and valid incentive required';end if;
  insert into homehelp_private.worker_incentives(worker_id,booking_id,amount_paise,reason,actor) values(b.worker_id,target,amount,reason,uid);
 else raise exception 'Unknown operations action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'ops_plus_'||action,target);return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.operations_plus(text,jsonb) to authenticated;
create function public.homehelp_operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.operations_plus(action,payload)$$;
revoke all on function public.homehelp_operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_operations_plus(text,jsonb) to authenticated;

create or replace function homehelp_private.booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; result jsonb; zone uuid; metres_value int; w public.worker_applications%rowtype;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='customer' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at desc),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.mode,b.total_paise,z.city,z.pincode,
   case when b.status='requested' and exists(select 1 from homehelp_private.order_reviews r where r.booking_id=b.id and r.state='waiting') then 'ops_waiting' when b.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else b.status end as status
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1)a on true
   where b.customer_id=uid order by b.created_at desc limit 100)q;return result;
 elsif action in ('worker','location','save_location') then
  select * into w from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified;
  if not found then raise exception 'Verified professional required';end if;
  if action='save_location' then
   perform 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified for update;
   if not found then raise exception 'Verified professional required';end if;
   zone:=(payload->>'zone_id')::uuid;metres_value:=(payload->>'max_metres')::int;
   if zone is null or metres_value is null or metres_value not between 100 and 50000 or not exists(select 1 from public.zones where id=zone and enabled) then raise exception 'Choose an active work area and valid travel preference';end if;
   insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(uid,zone,metres_value) on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
   return '{"ok":true}'::jsonb;
  elsif action='location' then
   select to_jsonb(q) into result from (select b.zone_id,b.max_metres,z.city,z.pincode from homehelp_private.worker_base_zones b join public.zones z on z.id=b.zone_id where b.worker_id=uid)q;return coalesce(result,'{}'::jsonb);
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.status,b.task_slugs,z.city,z.pincode,b.worker_earning_paise,
   coalesce(a.accepted,true) as accepted,
   case when b.status<>'assigned' or coalesce(a.accepted,true) then b.address else null end as address
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=uid order by d.id desc limit 1)a on true
   where b.worker_id=uid and b.status in ('assigned','en_route','in_progress','completed') order by case when b.status='completed' then 1 else 0 end,b.starts_at desc limit 100)q;return result;
 elsif action='admin' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  select jsonb_build_object(
   'requested',(select count(*) from public.bookings where status='requested'),
   'pending_offers',(select count(*) from homehelp_private.booking_offers where state='pending' and expires_at>now()),
   'confirmed',(select count(*) from public.bookings b where b.status='assigned' and coalesce((select accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true)),
   'in_progress',(select count(*) from public.bookings where status in ('en_route','in_progress')),
   'declined_today',(select count(*) from homehelp_private.booking_offers where state='declined' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'expired_today',(select count(*) from homehelp_private.booking_offers where state='expired' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'offers',coalesce((select jsonb_agg(to_jsonb(q) order by q.created_at desc) from (select o.id,o.booking_id,o.state,o.created_at,o.responded_at,o.expires_at,b.service_slug,b.status as booking_status,z.city,z.pincode,w.full_name,o.method,o.distance_metres from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 50)q),'[]'::jsonb)) into result;return result;
 else raise exception 'Unknown booking sync action';end if;
end;$$;
 or coalesce(length(trim(payload->>'address')),0) not between 10 and 500 then raise exception 'Enter valid contact details';end if;
  insert into homehelp_private.contact_profiles(user_id,full_name,phone,address) values(uid,trim(payload->>'full_name'),payload->>'phone',trim(payload->>'address')) on conflict(user_id) do update set full_name=excluded.full_name,phone=excluded.phone,address=excluded.address,updated_at=now();return '{"ok":true}'::jsonb;
 end if;
 if action='my_summary' then
  if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Approved professional required';end if;
  select jsonb_build_object('completed',(select count(*) from public.bookings where worker_id=uid and status='completed'),'accepted',(select count(*) from homehelp_private.booking_offers where worker_id=uid and state='accepted'),'rating',(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'reviews',(select count(*) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'incentives_paise',(select coalesce(sum(amount_paise),0) from homehelp_private.worker_incentives where worker_id=uid),'hub',(select jsonb_build_object('name',h.name,'city',z.city,'pincode',z.pincode,'active',h.active) from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id join public.zones z on z.id=h.zone_id where m.worker_id=uid),'incentives',coalesce((select jsonb_agg(to_jsonb(i)) from (select booking_id,amount_paise,reason,created_at from homehelp_private.worker_incentives where worker_id=uid order by created_at desc limit 25)i),'[]'::jsonb)) into result;return result;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));q:=left(trim(coalesce(payload->>'query','')),100);
 if action='orders' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select b.id,b.customer_id,u.email,u.phone,b.address,b.service_slug,b.minutes,b.status,b.starts_at,b.created_at,b.total_paise,b.worker_id,w.full_name as worker_name,z.city,z.pincode,coalesce(r.state,'automatic') as review_state,coalesce(r.reason,'') as review_reason,case when b.status='assigned' then coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true) else false end as worker_accepted from public.bookings b join auth.users u on u.id=b.customer_id join public.zones z on z.id=b.zone_id left join public.worker_applications w on w.user_id=b.worker_id left join homehelp_private.order_reviews r on r.booking_id=b.id where (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||b.id::text||' '||z.city||' '||z.pincode))>0) and (coalesce(payload->>'status','')='' or b.status=payload->>'status') order by b.created_at desc,b.id limit 25 offset off)x;return result;
 elsif action='review_order' then
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if state is null or state not in ('accepted','waiting','declined') or length(reason)>500 or (state<>'accepted' and length(reason)<3) then raise exception 'Choose valid action and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' then raise exception 'Only an unassigned request can be reviewed';end if;
  insert into homehelp_private.order_reviews values(target,state,reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  if state in ('waiting','declined') then update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=target and o.state='pending';end if;
  if state='declined' then update public.bookings set status='cancelled' where id=target;end if;
  if state='accepted' then delete from homehelp_private.dispatch_scan where booking_id=target;end if;
  insert into public.booking_events(booking_id,event,actor) values(target,'ops_'||state,uid);
 elsif action='customer_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select u.id,u.email,u.phone,u.created_at,u.email_confirmed_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u where coalesce(u.raw_app_meta_data->>'role','customer')='customer' and (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||u.id::text))>0) order by u.created_at desc,u.id limit 25 offset off)x;return result;
 elsif action='customer_details' then
  target:=(payload->>'id')::uuid;
  if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','customer')='customer') then raise exception 'Customer not found';end if;
  select jsonb_build_object('addresses',coalesce((select jsonb_agg(to_jsonb(a)) from (select label,address from public.customer_addresses where user_id=target limit 25)a),'[]'::jsonb),'bookings',coalesce((select jsonb_agg(to_jsonb(b)) from (select id,service_slug,status,starts_at,total_paise from public.bookings where customer_id=target order by created_at desc limit 25)b),'[]'::jsonb)) into result;return result;
 elsif action='hubs' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select h.id,h.name,h.zone_id,h.capacity,h.active,z.city,z.pincode,(select count(*) from homehelp_private.hub_members m where m.hub_id=h.id) as members from homehelp_private.hubs h join public.zones z on z.id=h.zone_id order by z.city,h.name limit 100)x;return result;
 elsif action='save_hub' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  nm:=trim(payload->>'name');z:=(payload->>'zone_id')::uuid;cap:=(payload->>'capacity')::int;
  if coalesce(length(nm),0) not between 2 and 100 or cap is null or cap not between 1 and 5000 or not exists(select 1 from public.zones where id=z) then raise exception 'Invalid hub';end if;
  select * into h from homehelp_private.hubs where name=nm and zone_id=z for update;
  if found and (select count(*) from homehelp_private.hub_members where hub_id=h.id)>cap then raise exception 'Capacity below existing membership';end if;
  insert into homehelp_private.hubs(name,zone_id,capacity,active) values(nm,z,cap,coalesce((payload->>'active')::boolean,false)) on conflict(name,zone_id) do update set capacity=excluded.capacity,active=excluded.active returning id into target;
 elsif action='assign_hub' then
  worker:=(payload->>'worker_id')::uuid;hub:=(payload->>'hub_id')::uuid;target:=worker;
  if not exists(select 1 from public.worker_applications where user_id=worker and status='approved' for update) then raise exception 'Approved professional required';end if;
  if hub is null then delete from homehelp_private.hub_members where worker_id=worker;
  else
   select * into h from homehelp_private.hubs where id=hub for update;
   if not found or not h.active then raise exception 'Active hub required';end if;
   if not exists(select 1 from public.worker_applications w join public.zones z on lower(trim(w.city))=lower(trim(z.city)) where w.user_id=worker and z.id=h.zone_id) then raise exception 'Worker and hub cities must match';end if;
   if (select count(*) from homehelp_private.hub_members where hub_id=hub and worker_id<>worker)>=h.capacity then raise exception 'Hub capacity reached';end if;
   insert into homehelp_private.hub_members(worker_id,hub_id) values(worker,hub) on conflict(worker_id) do update set hub_id=excluded.hub_id,assigned_at=now();
  end if;
 elsif action='performance' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,(select h.name from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id where m.worker_id=w.user_id) as hub_name,(select count(*) from public.bookings b where b.worker_id=w.user_id and b.status='completed') as completed,(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=w.user_id and b.status='completed') as rating,(select coalesce(sum(i.amount_paise),0) from homehelp_private.worker_incentives i where i.worker_id=w.user_id) as incentives_paise from public.worker_applications w where w.status='approved' and (q='' or position(lower(q) in lower(w.full_name||' '||w.city))>0) order by w.created_at desc,w.user_id limit 25 offset off)x;return result;
 elsif action='award_incentive' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'booking_id')::uuid;amount:=(payload->>'amount_paise')::int;reason:=trim(payload->>'reason');
  select * into b from public.bookings where id=target and status='completed' for update;
  if not found or b.worker_id is null or amount is null or amount not between 1 and 1000000 or coalesce(length(reason),0) not between 3 and 300 then raise exception 'Completed visit and valid incentive required';end if;
  insert into homehelp_private.worker_incentives(worker_id,booking_id,amount_paise,reason,actor) values(b.worker_id,target,amount,reason,uid);
 else raise exception 'Unknown operations action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'ops_plus_'||action,target);return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.operations_plus(text,jsonb) to authenticated;
create function public.homehelp_operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.operations_plus(action,payload)$$;
revoke all on function public.homehelp_operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_operations_plus(text,jsonb) to authenticated;

create or replace function homehelp_private.booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; result jsonb; zone uuid; metres_value int; w public.worker_applications%rowtype;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='customer' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at desc),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.mode,b.total_paise,z.city,z.pincode,
   case when b.status='requested' and exists(select 1 from homehelp_private.order_reviews r where r.booking_id=b.id and r.state='waiting') then 'ops_waiting' when b.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else b.status end as status
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1)a on true
   where b.customer_id=uid order by b.created_at desc limit 100)q;return result;
 elsif action in ('worker','location','save_location') then
  select * into w from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified;
  if not found then raise exception 'Verified professional required';end if;
  if action='save_location' then
   perform 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified for update;
   if not found then raise exception 'Verified professional required';end if;
   zone:=(payload->>'zone_id')::uuid;metres_value:=(payload->>'max_metres')::int;
   if zone is null or metres_value is null or metres_value not between 100 and 50000 or not exists(select 1 from public.zones where id=zone and enabled) then raise exception 'Choose an active work area and valid travel preference';end if;
   insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(uid,zone,metres_value) on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
   return '{"ok":true}'::jsonb;
  elsif action='location' then
   select to_jsonb(q) into result from (select b.zone_id,b.max_metres,z.city,z.pincode from homehelp_private.worker_base_zones b join public.zones z on z.id=b.zone_id where b.worker_id=uid)q;return coalesce(result,'{}'::jsonb);
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.status,b.task_slugs,z.city,z.pincode,b.worker_earning_paise,
   coalesce(a.accepted,true) as accepted,
   case when b.status<>'assigned' or coalesce(a.accepted,true) then b.address else null end as address
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=uid order by d.id desc limit 1)a on true
   where b.worker_id=uid and b.status in ('assigned','en_route','in_progress','completed') order by case when b.status='completed' then 1 else 0 end,b.starts_at desc limit 100)q;return result;
 elsif action='admin' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  select jsonb_build_object(
   'requested',(select count(*) from public.bookings where status='requested'),
   'pending_offers',(select count(*) from homehelp_private.booking_offers where state='pending' and expires_at>now()),
   'confirmed',(select count(*) from public.bookings b where b.status='assigned' and coalesce((select accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true)),
   'in_progress',(select count(*) from public.bookings where status in ('en_route','in_progress')),
   'declined_today',(select count(*) from homehelp_private.booking_offers where state='declined' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'expired_today',(select count(*) from homehelp_private.booking_offers where state='expired' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'offers',coalesce((select jsonb_agg(to_jsonb(q) order by q.created_at desc) from (select o.id,o.booking_id,o.state,o.created_at,o.responded_at,o.expires_at,b.service_slug,b.status as booking_status,z.city,z.pincode,w.full_name,o.method,o.distance_metres from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 50)q),'[]'::jsonb)) into result;return result;
 else raise exception 'Unknown booking sync action';end if;
end;$$;
),address text not null check(length(trim(address)) between 10 and 500),updated_at timestamptz not null default now());
alter table homehelp_private.contact_profiles enable row level security;
revoke all on homehelp_private.contact_profiles from public,anon,authenticated;
create table homehelp_private.order_reviews(booking_id uuid primary key references public.bookings(id),state text not null check(state in ('accepted','waiting','declined')),reason text not null check(length(reason)<=500),actor uuid not null references auth.users(id),updated_at timestamptz not null default now());
create table homehelp_private.hubs(id uuid primary key default gen_random_uuid(),name text not null check(length(trim(name)) between 2 and 100),zone_id uuid not null references public.zones(id),capacity integer not null check(capacity between 1 and 5000),active boolean not null default false,unique(name,zone_id));
create table homehelp_private.hub_members(worker_id uuid primary key references auth.users(id),hub_id uuid not null references homehelp_private.hubs(id),assigned_at timestamptz not null default now());
create table homehelp_private.worker_incentives(id uuid primary key default gen_random_uuid(),worker_id uuid not null references auth.users(id),booking_id uuid not null references public.bookings(id),amount_paise integer not null check(amount_paise between 1 and 1000000),reason text not null check(length(trim(reason)) between 3 and 300),actor uuid not null references auth.users(id),created_at timestamptz not null default now(),unique(booking_id));
alter table homehelp_private.order_reviews enable row level security;
alter table homehelp_private.hubs enable row level security;
alter table homehelp_private.hub_members enable row level security;
alter table homehelp_private.worker_incentives enable row level security;
revoke all on homehelp_private.order_reviews,homehelp_private.hubs,homehelp_private.hub_members,homehelp_private.worker_incentives from public,anon,authenticated;
create index hub_members_hub_idx on homehelp_private.hub_members(hub_id);
create index worker_incentives_worker_idx on homehelp_private.worker_incentives(worker_id,created_at desc);
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; payout integer; begin
 -- Serialize dispatch invocations without blocking a caller; row locks still protect booking updates.
 if not pg_try_advisory_xact_lock(173302,904) then return 0; end if;
 update homehelp_private.booking_offers set state='expired',responded_at=clock_timestamp() where state='pending' and expires_at<=clock_timestamp();
 -- Withdraw offers that no longer satisfy eligibility, including disabled coverage or changes to a shift.
 update homehelp_private.booking_offers o set state='withdrawn',responded_at=clock_timestamp()
 from public.bookings j where j.id=o.booking_id and o.state='pending' and (j.status<>'requested' or not homehelp_private.offer_eligible(j,o.worker_id,greatest(j.starts_at,now())));
 -- Expire unanswered new assignments only; existing assignments are untouched.
 for b in select j.* from public.bookings j
 join lateral (select a.created_at,a.accepted_at from homehelp_private.dispatch_attempts a where a.booking_id=j.id and a.worker_id=j.worker_id order by a.id desc limit 1) attempt on true
 where j.status='assigned' and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='response_timeout' and d.next_retry_at>now()) and attempt.created_at<=now()-case when j.mode='instant' then interval '5 minutes' else interval '15 minutes' end
 and attempt.accepted_at is null
 order by j.starts_at,j.id limit 100 for update of j skip locked loop
 begin
 -- Recheck after acquiring the booking lock. An acceptance can commit while a scan waits.
 if (select a.accepted_at is not null from homehelp_private.dispatch_attempts a where a.booking_id=b.id and a.worker_id=b.worker_id order by a.id desc limit 1) then continue; end if;
 update public.bookings set worker_id=null,status='requested' where id=b.id and status='assigned' and worker_id=b.worker_id;
 if not found then continue; end if;
 insert into public.booking_events(booking_id,event) values(b.id,'assignment_response_timeout');
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='response_timeout';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'response_timeout',SQLSTATE);
 end;
 end loop;
 for b in select j.* from public.bookings j left join homehelp_private.dispatch_scan scan on scan.booking_id=j.id
 where j.status='requested' and not exists(select 1 from homehelp_private.order_reviews r where r.booking_id=j.id and r.state='waiting') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=j.id and o.state='pending') and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='allocation' and d.next_retry_at>now())
 and j.starts_at between now()-interval '30 minutes' and now()+interval '24 hours'
 order by scan.checked_at asc nulls first,j.starts_at,j.id limit 100 for update of j skip locked loop
 insert into homehelp_private.dispatch_scan(booking_id,checked_at) values(b.id,clock_timestamp()) on conflict(booking_id) do update set checked_at=excluded.checked_at;
 begin
 candidate:=null; chosen_distance:=null;
 select w.user_id, case when base.zone_id=b.zone_id then 0 else route.metres end into candidate, chosen_distance
 from public.worker_applications w
 left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id
 left join homehelp_private.locality_distances route on route.zone_a=least(base.zone_id,b.zone_id) and route.zone_b=greatest(base.zone_id,b.zone_id) and base.zone_id is not null
 where homehelp_private.offer_eligible(b,w.user_id,greatest(b.starts_at,now())) and not exists(select 1 from homehelp_private.booking_offers o where o.worker_id=w.user_id and o.state='pending') and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=w.user_id and o.starts_at=b.starts_at and o.state in ('declined','expired')) and not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id)
 and (base.zone_id is null or base.zone_id=b.zone_id or (route.metres is not null and route.metres<=base.max_metres))
 and w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (case when base.zone_id=b.zone_id then 0 when route.metres is not null then 1 else 2 end), route.metres asc nulls last, (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')))) then
 select floor(b.total_paise::numeric*share_bps/10000)::int into payout from public.professional_pay_rules where zone_id=b.zone_id and service_slug=b.service_slug and enabled;
 if payout is not null then
 insert into homehelp_private.booking_offers(booking_id,worker_id,starts_at,expires_at,earning_paise,distance_metres,method) values(b.id,candidate,b.starts_at,clock_timestamp()+interval '2 minutes',payout,chosen_distance,case when chosen_distance=0 then 'same_pin' when chosen_distance is not null then 'configured_distance' else 'declared_service_zone' end) on conflict do nothing;
 if found then n:=n+1;end if;
 end if;
 end if; end if;
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='allocation';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'allocation',SQLSTATE);
 end;
 end loop;
 delete from homehelp_private.dispatch_scan scan using public.bookings j where j.id=scan.booking_id and j.status<>'requested';
 return n;
end; $function$;

create function homehelp_private.operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; worker uuid; hub uuid; z uuid; b public.bookings%rowtype; h homehelp_private.hubs%rowtype; state text; reason text; nm text; amount int; cap int; off int; q text; result jsonb;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='my_summary' then
  if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Approved professional required';end if;
  select jsonb_build_object('completed',(select count(*) from public.bookings where worker_id=uid and status='completed'),'accepted',(select count(*) from homehelp_private.booking_offers where worker_id=uid and state='accepted'),'rating',(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'reviews',(select count(*) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'incentives_paise',(select coalesce(sum(amount_paise),0) from homehelp_private.worker_incentives where worker_id=uid),'hub',(select jsonb_build_object('name',h.name,'city',z.city,'pincode',z.pincode,'active',h.active) from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id join public.zones z on z.id=h.zone_id where m.worker_id=uid),'incentives',coalesce((select jsonb_agg(to_jsonb(i)) from (select booking_id,amount_paise,reason,created_at from homehelp_private.worker_incentives where worker_id=uid order by created_at desc limit 25)i),'[]'::jsonb)) into result;return result;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));q:=left(trim(coalesce(payload->>'query','')),100);
 if action='orders' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select b.id,b.customer_id,u.email,u.phone,b.address,b.service_slug,b.minutes,b.status,b.starts_at,b.created_at,b.total_paise,b.worker_id,w.full_name as worker_name,z.city,z.pincode,coalesce(r.state,'automatic') as review_state,coalesce(r.reason,'') as review_reason,case when b.status='assigned' then coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true) else false end as worker_accepted from public.bookings b join auth.users u on u.id=b.customer_id join public.zones z on z.id=b.zone_id left join public.worker_applications w on w.user_id=b.worker_id left join homehelp_private.order_reviews r on r.booking_id=b.id where (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||b.id::text||' '||z.city||' '||z.pincode))>0) and (coalesce(payload->>'status','')='' or b.status=payload->>'status') order by b.created_at desc,b.id limit 25 offset off)x;return result;
 elsif action='review_order' then
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if state is null or state not in ('accepted','waiting','declined') or length(reason)>500 or (state<>'accepted' and length(reason)<3) then raise exception 'Choose valid action and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' then raise exception 'Only an unassigned request can be reviewed';end if;
  insert into homehelp_private.order_reviews values(target,state,reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  if state in ('waiting','declined') then update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=target and o.state='pending';end if;
  if state='declined' then update public.bookings set status='cancelled' where id=target;end if;
  if state='accepted' then delete from homehelp_private.dispatch_scan where booking_id=target;end if;
  insert into public.booking_events(booking_id,event,actor) values(target,'ops_'||state,uid);
 elsif action='customer_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select u.id,u.email,u.phone,u.created_at,u.email_confirmed_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u where coalesce(u.raw_app_meta_data->>'role','customer')='customer' and (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||u.id::text))>0) order by u.created_at desc,u.id limit 25 offset off)x;return result;
 elsif action='customer_details' then
  target:=(payload->>'id')::uuid;
  if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','customer')='customer') then raise exception 'Customer not found';end if;
  select jsonb_build_object('addresses',coalesce((select jsonb_agg(to_jsonb(a)) from (select label,address from public.customer_addresses where user_id=target limit 25)a),'[]'::jsonb),'bookings',coalesce((select jsonb_agg(to_jsonb(b)) from (select id,service_slug,status,starts_at,total_paise from public.bookings where customer_id=target order by created_at desc limit 25)b),'[]'::jsonb)) into result;return result;
 elsif action='hubs' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select h.id,h.name,h.zone_id,h.capacity,h.active,z.city,z.pincode,(select count(*) from homehelp_private.hub_members m where m.hub_id=h.id) as members from homehelp_private.hubs h join public.zones z on z.id=h.zone_id order by z.city,h.name limit 100)x;return result;
 elsif action='save_hub' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  nm:=trim(payload->>'name');z:=(payload->>'zone_id')::uuid;cap:=(payload->>'capacity')::int;
  if coalesce(length(nm),0) not between 2 and 100 or cap is null or cap not between 1 and 5000 or not exists(select 1 from public.zones where id=z) then raise exception 'Invalid hub';end if;
  select * into h from homehelp_private.hubs where name=nm and zone_id=z for update;
  if found and (select count(*) from homehelp_private.hub_members where hub_id=h.id)>cap then raise exception 'Capacity below existing membership';end if;
  insert into homehelp_private.hubs(name,zone_id,capacity,active) values(nm,z,cap,coalesce((payload->>'active')::boolean,false)) on conflict(name,zone_id) do update set capacity=excluded.capacity,active=excluded.active returning id into target;
 elsif action='assign_hub' then
  worker:=(payload->>'worker_id')::uuid;hub:=(payload->>'hub_id')::uuid;target:=worker;
  if not exists(select 1 from public.worker_applications where user_id=worker and status='approved' for update) then raise exception 'Approved professional required';end if;
  if hub is null then delete from homehelp_private.hub_members where worker_id=worker;
  else
   select * into h from homehelp_private.hubs where id=hub for update;
   if not found or not h.active then raise exception 'Active hub required';end if;
   if not exists(select 1 from public.worker_applications w join public.zones z on lower(trim(w.city))=lower(trim(z.city)) where w.user_id=worker and z.id=h.zone_id) then raise exception 'Worker and hub cities must match';end if;
   if (select count(*) from homehelp_private.hub_members where hub_id=hub and worker_id<>worker)>=h.capacity then raise exception 'Hub capacity reached';end if;
   insert into homehelp_private.hub_members(worker_id,hub_id) values(worker,hub) on conflict(worker_id) do update set hub_id=excluded.hub_id,assigned_at=now();
  end if;
 elsif action='performance' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,(select h.name from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id where m.worker_id=w.user_id) as hub_name,(select count(*) from public.bookings b where b.worker_id=w.user_id and b.status='completed') as completed,(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=w.user_id and b.status='completed') as rating,(select coalesce(sum(i.amount_paise),0) from homehelp_private.worker_incentives i where i.worker_id=w.user_id) as incentives_paise from public.worker_applications w where w.status='approved' and (q='' or position(lower(q) in lower(w.full_name||' '||w.city))>0) order by w.created_at desc,w.user_id limit 25 offset off)x;return result;
 elsif action='award_incentive' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'booking_id')::uuid;amount:=(payload->>'amount_paise')::int;reason:=trim(payload->>'reason');
  select * into b from public.bookings where id=target and status='completed' for update;
  if not found or b.worker_id is null or amount is null or amount not between 1 and 1000000 or coalesce(length(reason),0) not between 3 and 300 then raise exception 'Completed visit and valid incentive required';end if;
  insert into homehelp_private.worker_incentives(worker_id,booking_id,amount_paise,reason,actor) values(b.worker_id,target,amount,reason,uid);
 else raise exception 'Unknown operations action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'ops_plus_'||action,target);return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.operations_plus(text,jsonb) to authenticated;
create function public.homehelp_operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.operations_plus(action,payload)$$;
revoke all on function public.homehelp_operations_plus(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_operations_plus(text,jsonb) to authenticated;

create or replace function homehelp_private.booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; result jsonb; zone uuid; metres_value int; w public.worker_applications%rowtype;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='customer' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at desc),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.mode,b.total_paise,z.city,z.pincode,
   case when b.status='requested' and exists(select 1 from homehelp_private.order_reviews r where r.booking_id=b.id and r.state='waiting') then 'ops_waiting' when b.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else b.status end as status
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1)a on true
   where b.customer_id=uid order by b.created_at desc limit 100)q;return result;
 elsif action in ('worker','location','save_location') then
  select * into w from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified;
  if not found then raise exception 'Verified professional required';end if;
  if action='save_location' then
   perform 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified for update;
   if not found then raise exception 'Verified professional required';end if;
   zone:=(payload->>'zone_id')::uuid;metres_value:=(payload->>'max_metres')::int;
   if zone is null or metres_value is null or metres_value not between 100 and 50000 or not exists(select 1 from public.zones where id=zone and enabled) then raise exception 'Choose an active work area and valid travel preference';end if;
   insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(uid,zone,metres_value) on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
   return '{"ok":true}'::jsonb;
  elsif action='location' then
   select to_jsonb(q) into result from (select b.zone_id,b.max_metres,z.city,z.pincode from homehelp_private.worker_base_zones b join public.zones z on z.id=b.zone_id where b.worker_id=uid)q;return coalesce(result,'{}'::jsonb);
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.status,b.task_slugs,z.city,z.pincode,b.worker_earning_paise,
   coalesce(a.accepted,true) as accepted,
   case when b.status<>'assigned' or coalesce(a.accepted,true) then b.address else null end as address
   from public.bookings b join public.zones z on z.id=b.zone_id
   left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=uid order by d.id desc limit 1)a on true
   where b.worker_id=uid and b.status in ('assigned','en_route','in_progress','completed') order by case when b.status='completed' then 1 else 0 end,b.starts_at desc limit 100)q;return result;
 elsif action='admin' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  select jsonb_build_object(
   'requested',(select count(*) from public.bookings where status='requested'),
   'pending_offers',(select count(*) from homehelp_private.booking_offers where state='pending' and expires_at>now()),
   'confirmed',(select count(*) from public.bookings b where b.status='assigned' and coalesce((select accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true)),
   'in_progress',(select count(*) from public.bookings where status in ('en_route','in_progress')),
   'declined_today',(select count(*) from homehelp_private.booking_offers where state='declined' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'expired_today',(select count(*) from homehelp_private.booking_offers where state='expired' and (responded_at at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date),
   'offers',coalesce((select jsonb_agg(to_jsonb(q) order by q.created_at desc) from (select o.id,o.booking_id,o.state,o.created_at,o.responded_at,o.expires_at,b.service_slug,b.status as booking_status,z.city,z.pincode,w.full_name,o.method,o.distance_metres from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 50)q),'[]'::jsonb)) into result;return result;
 else raise exception 'Unknown booking sync action';end if;
end;$$;

-- Restrict legacy direct worker reads to active, confirmed visits. Completed history uses the redacted worker RPC.
create function homehelp_private.worker_booking_visible(booking uuid,worker uuid,visit_status text) returns boolean
language sql stable security definer set search_path='' as $$
 select worker=auth.uid() and visit_status in ('assigned','en_route','in_progress') and exists(select 1 from public.worker_applications w where w.user_id=worker and w.status='approved' and w.kyc_verified and w.training_verified) and coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=booking and d.worker_id=worker order by d.id desc limit 1),true)
$$;
revoke all on function homehelp_private.worker_booking_visible(uuid,uuid,text) from public,anon,authenticated;
grant execute on function homehelp_private.worker_booking_visible(uuid,uuid,text) to authenticated;
alter policy booking_read on public.bookings using(customer_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin') or homehelp_private.worker_booking_visible(id,worker_id,status));
