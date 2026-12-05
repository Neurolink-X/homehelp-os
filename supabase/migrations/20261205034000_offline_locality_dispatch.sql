-- Offline locality ranking. No GPS, geocoding, external API, or fabricated distance.
-- Retain exact service-zone slots and every pre-existing eligibility gate.
create table homehelp_private.worker_base_zones (
 worker_id uuid primary key references auth.users(id),
 zone_id uuid not null references public.zones(id),
 max_metres integer not null default 10000 check(max_metres between 100 and 50000),
 updated_at timestamptz not null default now()
);
create table homehelp_private.locality_distances (
 zone_a uuid not null references public.zones(id),
 zone_b uuid not null references public.zones(id),
 metres integer not null check(metres between 1 and 100000),
 updated_at timestamptz not null default now(),
 primary key(zone_a,zone_b), check(zone_a<zone_b)
);
create table homehelp_private.dispatch_declines (
 booking_id uuid not null references public.bookings(id),
 worker_id uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 primary key(booking_id,worker_id)
);
create table homehelp_private.dispatch_attempts (
 id bigint generated always as identity primary key,
 booking_id uuid not null references public.bookings(id),
 worker_id uuid not null references auth.users(id),
 distance_metres integer,
 method text not null check(method in ('same_pin','configured_distance','declared_service_zone')),
 created_at timestamptz not null default now()
);
create index dispatch_attempts_booking_idx on homehelp_private.dispatch_attempts(booking_id,created_at desc);
alter table homehelp_private.worker_base_zones enable row level security;
alter table homehelp_private.locality_distances enable row level security;
alter table homehelp_private.dispatch_declines enable row level security;
alter table homehelp_private.dispatch_attempts enable row level security;
revoke all on homehelp_private.worker_base_zones,homehelp_private.locality_distances,homehelp_private.dispatch_declines,homehelp_private.dispatch_attempts from public,anon,authenticated;

-- Keep a released assignment out of the next allocation; a new scheduled time is a new attempt.
create function homehelp_private.record_dispatch_release() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if new.status='requested' and new.worker_id is null then
  if new.starts_at is distinct from old.starts_at then
   delete from homehelp_private.dispatch_declines where booking_id=new.id;
  elsif old.worker_id is not null and old.status='assigned' then
   insert into homehelp_private.dispatch_declines(booking_id,worker_id) values(new.id,old.worker_id) on conflict do nothing;
  end if;
 end if;
 return new;
end;
$$;
revoke all on function homehelp_private.record_dispatch_release() from public,anon,authenticated;
create trigger dispatch_release after update on public.bookings for each row execute function homehelp_private.record_dispatch_release();

-- Isolate a failed booking from other visits; keep only operational codes.
create table homehelp_private.dispatch_recovery (
 booking_id uuid not null references public.bookings(id),
 stage text not null check(stage in ('allocation','response_timeout')),
 sqlstate_code text not null check(sqlstate_code ~ '^[A-Z0-9]{5}(action text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); account_role text; b public.bookings%rowtype;
 w uuid; za uuid; zb uuid; metres_value integer;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 select raw_app_meta_data->>'role' into account_role from auth.users where id=uid;
 if action in ('accept','decline') then
  select * into b from public.bookings where id=(payload->>'booking_id')::uuid for update;
  if not found or b.worker_id is distinct from uid or b.status<>'assigned' or not exists
    (select 1 from public.worker_applications where user_id=uid and status='approved') then
   raise exception 'Assigned professional required';
  end if;
  if action='decline' then
   update public.bookings set worker_id=null,status='requested' where id=b.id;
   insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_declined',uid);
  else
   if not exists(select 1 from public.booking_events where booking_id=b.id and event='worker_accepted' and actor=uid and created_at>=coalesce((select max(created_at) from homehelp_private.dispatch_attempts where booking_id=b.id and worker_id=uid),b.created_at)) then
    insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_accepted',uid);
   end if;
  end if;
  return jsonb_build_object('ok',true);
 end if;
 if coalesce(account_role,'') not in ('admin','super_admin') then raise exception 'Admin permission required'; end if;
 if action='recovery' then
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.last_failure_at desc) from
   (select d.booking_id,d.stage,d.sqlstate_code,d.failures,d.last_failure_at,d.next_retry_at,b.status
    from homehelp_private.dispatch_recovery d join public.bookings b on b.id=d.booking_id
    where b.status in ('requested','assigned') order by d.last_failure_at desc limit 100) x),'[]'::jsonb);
 elsif action='retry_recovery' then
  update homehelp_private.dispatch_recovery d set next_retry_at=now()
  where d.booking_id=(payload->>'booking_id')::uuid and exists(select 1 from public.bookings j where j.id=d.booking_id and j.status in ('requested','assigned'));
  return jsonb_build_object('ok',true);
 elsif action='config' then
  return jsonb_build_object(
   'zones',coalesce((select jsonb_agg(to_jsonb(z) order by z.city,z.pincode) from (select id,city,pincode from public.zones where enabled) z),'[]'::jsonb),
   'workers',coalesce((select jsonb_agg(to_jsonb(x) order by x.full_name,x.user_id) from
     (select w.user_id,w.full_name,w.city,base.zone_id,base.max_metres from public.worker_applications w left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id where w.status='approved' order by w.full_name,w.user_id limit 100 offset least(100000,greatest(0,coalesce((payload->>'offset')::integer,0)))) x),'[]'::jsonb),
   'distances',coalesce((select jsonb_agg(to_jsonb(d)) from (select zone_a,zone_b,metres,updated_at from homehelp_private.locality_distances order by updated_at desc limit 100) d),'[]'::jsonb));
 elsif action='history' then
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc) from (select id,worker_id,distance_metres,method,created_at from homehelp_private.dispatch_attempts where booking_id=(payload->>'booking_id')::uuid order by id desc limit 100) a),'[]'::jsonb);
 elsif action='set_base' then
  w:=(payload->>'worker_id')::uuid; za:=(payload->>'zone_id')::uuid;
  metres_value:=coalesce((payload->>'max_metres')::integer,10000);
  if not exists(select 1 from public.worker_applications where user_id=w and status='approved') or not exists(select 1 from public.zones where id=za and enabled) then raise exception 'Choose an approved worker and enabled locality'; end if;
  insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(w,za,metres_value)
  on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
 elsif action='clear_base' then
  delete from homehelp_private.worker_base_zones where worker_id=(payload->>'worker_id')::uuid;
 elsif action in ('set_distance','clear_distance') then
  if account_role<>'super_admin' then raise exception 'Super admin permission required'; end if;
  za:=(payload->>'zone_a')::uuid; zb:=(payload->>'zone_b')::uuid;
  if za is null or zb is null or za=zb then raise exception 'Choose two different localities'; end if;
  if action='clear_distance' then
   delete from homehelp_private.locality_distances where zone_a=least(za,zb) and zone_b=greatest(za,zb);
  else
   if not exists(select 1 from public.zones a join public.zones c on lower(trim(a.city))=lower(trim(c.city)) where a.id=za and c.id=zb and a.enabled and c.enabled) then raise exception 'Choose enabled localities in the same city'; end if;
   metres_value:=(payload->>'metres')::integer;
   insert into homehelp_private.locality_distances(zone_a,zone_b,metres) values(least(za,zb),greatest(za,zb),metres_value)
   on conflict(zone_a,zone_b) do update set metres=excluded.metres,updated_at=now();
  end if;
 else raise exception 'Unknown dispatch operation';
 end if;
 return jsonb_build_object('ok',true);
end;
$$;
revoke all on function homehelp_private.locality_dispatch_control(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.locality_dispatch_control(text,jsonb) to authenticated;
create function public.homehelp_locality_dispatch(action text,payload jsonb default '{}'::jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select homehelp_private.locality_dispatch_control(action,payload);
$$;
revoke all on function public.homehelp_locality_dispatch(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_locality_dispatch(text,jsonb) to authenticated;
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; begin
 -- Expire unanswered new assignments only; existing assignments are untouched.
 for b in select j.* from public.bookings j
 join lateral (select a.created_at from homehelp_private.dispatch_attempts a where a.booking_id=j.id and a.worker_id=j.worker_id order by a.id desc limit 1) attempt on true
 where j.status='assigned' and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='response_timeout' and d.next_retry_at>now()) and attempt.created_at<=now()-case when j.mode='instant' then interval '5 minutes' else interval '15 minutes' end
 and not exists(select 1 from public.booking_events ev where ev.booking_id=j.id and ev.actor=j.worker_id and ev.event='worker_accepted' and ev.created_at>=attempt.created_at)
 order by j.starts_at,j.id limit 100 for update of j skip locked loop
 begin
 update public.bookings set worker_id=null,status='requested' where id=b.id;
 insert into public.booking_events(booking_id,event) values(b.id,'assignment_response_timeout');
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='response_timeout';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'response_timeout',SQLSTATE);
 end;
 end loop;
 for b in select * from public.bookings where status='requested' and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=bookings.id and d.stage='allocation' and d.next_retry_at>now()) and starts_at between now()-interval '30 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 begin
 candidate:=null; chosen_distance:=null;
 select w.user_id, case when base.zone_id=b.zone_id then 0 else route.metres end into candidate, chosen_distance
 from public.worker_applications w
 left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id
 left join homehelp_private.locality_distances route on route.zone_a=least(base.zone_id,b.zone_id) and route.zone_b=greatest(base.zone_id,b.zone_id) and base.zone_id is not null
 where not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id)
 and (base.zone_id is null or base.zone_id=b.zone_id or (route.metres is not null and route.metres<=base.max_metres))
 and w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (case when base.zone_id=b.zone_id then 0 when route.metres is not null then 1 else 2 end), route.metres asc nulls last, (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method) values(b.id,candidate,chosen_distance,case when chosen_distance=0 then 'same_pin' when chosen_distance is not null then 'configured_distance' else 'declared_service_zone' end); n:=n+1;
 end if; end if;
 delete from homehelp_private.dispatch_recovery where booking_id=b.id and stage='allocation';
 exception when others then
  perform homehelp_private.record_dispatch_failure(b.id,'allocation',SQLSTATE);
 end;
 end loop; return n;
end; $function$;

),
 failures integer not null default 1,
 last_failure_at timestamptz not null default now(),
 next_retry_at timestamptz not null default now(),
 primary key(booking_id,stage)
);
alter table homehelp_private.dispatch_recovery enable row level security;
revoke all on homehelp_private.dispatch_recovery from public,anon,authenticated;
create function homehelp_private.record_dispatch_failure(p_booking uuid,p_stage text,p_code text)
returns void language sql set search_path='' as $
 insert into homehelp_private.dispatch_recovery(booking_id,stage,sqlstate_code,next_retry_at)
 values(p_booking,p_stage,p_code,now()+interval '1 minute')
 on conflict(booking_id,stage) do update set
 failures=dispatch_recovery.failures+1,sqlstate_code=excluded.sqlstate_code,last_failure_at=now(),
 next_retry_at=now()+make_interval(mins=>least(15,dispatch_recovery.failures+1));
$;
revoke all on function homehelp_private.record_dispatch_failure(uuid,text,text) from public,anon,authenticated;

create function homehelp_private.locality_dispatch_control(action text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); account_role text; b public.bookings%rowtype;
 w uuid; za uuid; zb uuid; metres_value integer;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 select raw_app_meta_data->>'role' into account_role from auth.users where id=uid;
 if action in ('accept','decline') then
  select * into b from public.bookings where id=(payload->>'booking_id')::uuid for update;
  if not found or b.worker_id is distinct from uid or b.status<>'assigned' or not exists
    (select 1 from public.worker_applications where user_id=uid and status='approved') then
   raise exception 'Assigned professional required';
  end if;
  if action='decline' then
   update public.bookings set worker_id=null,status='requested' where id=b.id;
   insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_declined',uid);
  else
   if not exists(select 1 from public.booking_events where booking_id=b.id and event='worker_accepted' and actor=uid and created_at>=coalesce((select max(created_at) from homehelp_private.dispatch_attempts where booking_id=b.id and worker_id=uid),b.created_at)) then
    insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_accepted',uid);
   end if;
  end if;
  return jsonb_build_object('ok',true);
 end if;
 if coalesce(account_role,'') not in ('admin','super_admin') then raise exception 'Admin permission required'; end if;
 if action='config' then
  return jsonb_build_object(
   'zones',coalesce((select jsonb_agg(to_jsonb(z) order by z.city,z.pincode) from (select id,city,pincode from public.zones where enabled) z),'[]'::jsonb),
   'workers',coalesce((select jsonb_agg(to_jsonb(x) order by x.full_name,x.user_id) from
     (select w.user_id,w.full_name,w.city,base.zone_id,base.max_metres from public.worker_applications w left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id where w.status='approved' order by w.full_name,w.user_id limit 100 offset least(100000,greatest(0,coalesce((payload->>'offset')::integer,0)))) x),'[]'::jsonb),
   'distances',coalesce((select jsonb_agg(to_jsonb(d)) from (select zone_a,zone_b,metres,updated_at from homehelp_private.locality_distances order by updated_at desc limit 100) d),'[]'::jsonb));
 elsif action='history' then
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc) from (select id,worker_id,distance_metres,method,created_at from homehelp_private.dispatch_attempts where booking_id=(payload->>'booking_id')::uuid order by id desc limit 100) a),'[]'::jsonb);
 elsif action='set_base' then
  w:=(payload->>'worker_id')::uuid; za:=(payload->>'zone_id')::uuid;
  metres_value:=coalesce((payload->>'max_metres')::integer,10000);
  if not exists(select 1 from public.worker_applications where user_id=w and status='approved') or not exists(select 1 from public.zones where id=za and enabled) then raise exception 'Choose an approved worker and enabled locality'; end if;
  insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(w,za,metres_value)
  on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=excluded.max_metres,updated_at=now();
 elsif action='clear_base' then
  delete from homehelp_private.worker_base_zones where worker_id=(payload->>'worker_id')::uuid;
 elsif action in ('set_distance','clear_distance') then
  if account_role<>'super_admin' then raise exception 'Super admin permission required'; end if;
  za:=(payload->>'zone_a')::uuid; zb:=(payload->>'zone_b')::uuid;
  if za is null or zb is null or za=zb then raise exception 'Choose two different localities'; end if;
  if action='clear_distance' then
   delete from homehelp_private.locality_distances where zone_a=least(za,zb) and zone_b=greatest(za,zb);
  else
   if not exists(select 1 from public.zones a join public.zones c on lower(trim(a.city))=lower(trim(c.city)) where a.id=za and c.id=zb and a.enabled and c.enabled) then raise exception 'Choose enabled localities in the same city'; end if;
   metres_value:=(payload->>'metres')::integer;
   insert into homehelp_private.locality_distances(zone_a,zone_b,metres) values(least(za,zb),greatest(za,zb),metres_value)
   on conflict(zone_a,zone_b) do update set metres=excluded.metres,updated_at=now();
  end if;
 else raise exception 'Unknown dispatch operation';
 end if;
 return jsonb_build_object('ok',true);
end;
$$;
revoke all on function homehelp_private.locality_dispatch_control(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.locality_dispatch_control(text,jsonb) to authenticated;
create function public.homehelp_locality_dispatch(action text,payload jsonb default '{}'::jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select homehelp_private.locality_dispatch_control(action,payload);
$$;
revoke all on function public.homehelp_locality_dispatch(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_locality_dispatch(text,jsonb) to authenticated;
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; begin
 -- Expire unanswered new assignments only; existing assignments are untouched.
 for b in select j.* from public.bookings j
 join lateral (select a.created_at from homehelp_private.dispatch_attempts a where a.booking_id=j.id and a.worker_id=j.worker_id order by a.id desc limit 1) attempt on true
 where j.status='assigned' and attempt.created_at<=now()-case when j.mode='instant' then interval '5 minutes' else interval '15 minutes' end
 and not exists(select 1 from public.booking_events ev where ev.booking_id=j.id and ev.actor=j.worker_id and ev.event='worker_accepted' and ev.created_at>=attempt.created_at)
 order by j.starts_at,j.id limit 100 for update of j skip locked loop
 update public.bookings set worker_id=null,status='requested' where id=b.id;
 insert into public.booking_events(booking_id,event) values(b.id,'assignment_response_timeout');
 end loop;
 for b in select * from public.bookings where status='requested' and starts_at between now()-interval '30 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 candidate:=null; chosen_distance:=null;
 select w.user_id, case when base.zone_id=b.zone_id then 0 else route.metres end into candidate, chosen_distance
 from public.worker_applications w
 left join homehelp_private.worker_base_zones base on base.worker_id=w.user_id
 left join homehelp_private.locality_distances route on route.zone_a=least(base.zone_id,b.zone_id) and route.zone_b=greatest(base.zone_id,b.zone_id) and base.zone_id is not null
 where not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id)
 and (base.zone_id is null or base.zone_id=b.zone_id or (route.metres is not null and route.metres<=base.max_metres))
 and w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (case when base.zone_id=b.zone_id then 0 when route.metres is not null then 1 else 2 end), route.metres asc nulls last, (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method) values(b.id,candidate,chosen_distance,case when chosen_distance=0 then 'same_pin' when chosen_distance is not null then 'configured_distance' else 'declared_service_zone' end); n:=n+1;
 end if; end if;
 end loop; return n;
end; $function$;

