-- Authoritative read model, owned location preference and offer recovery. No GPS or paid APIs.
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
 where j.status='requested' and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=j.id and o.state='pending') and not exists(select 1 from homehelp_private.dispatch_recovery d where d.booking_id=j.id and d.stage='allocation' and d.next_retry_at>now())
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

create or replace function homehelp_private.worker_offer(action text,target uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();v_o homehelp_private.booking_offers%rowtype;v_b public.bookings%rowtype;v jsonb;st timestamptz;pay int;
begin
if uid is null then raise exception 'Authentication required';end if;
if action='customer_list' then
 return coalesce((select jsonb_agg(to_jsonb(x)) from (select j.id,j.service_slug,j.starts_at,case when j.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else j.status end as status from public.bookings j left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=j.id and d.worker_id=j.worker_id order by d.id desc limit 1) a on true where j.customer_id=uid and j.status in ('requested','assigned','en_route','in_progress','expired') order by j.starts_at limit 30) x),'[]'::jsonb);
end if;
if action='admin_list' then
if coalesce(homehelp_private.current_role(),'') not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select o.id,o.booking_id,o.state,o.expires_at,b.service_slug,z.city,z.pincode,w.full_name from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 100)x;return v;
end if;
if not exists(select 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified) then raise exception 'Verified professional required';end if;
if action='list' then
select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select o.id,b.service_slug,b.minutes,b.starts_at,b.task_slugs,z.city,z.pincode,o.expires_at,o.earning_paise from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id where o.worker_id=uid and o.state='pending' and o.expires_at>now() and b.status='requested' order by o.created_at)x;return v;end if;
if action not in ('accept','decline','release') then raise exception 'Unknown offer action';end if;
if action='release' then select * into v_b from public.bookings where id=target for update;
if not found or v_b.worker_id is distinct from uid or v_b.status<>'assigned' then raise exception 'Only your accepted unstarted visit can be released';end if;
update public.bookings set status='requested',worker_id=null where id=v_b.id;update homehelp_private.booking_offers set state='withdrawn',responded_at=now() where booking_id=v_b.id and worker_id=uid and state='accepted';delete from homehelp_private.dispatch_scan where booking_id=v_b.id;insert into public.booking_events(booking_id,event,actor) values(v_b.id,'worker_released',uid);return '{"ok":true}'::jsonb;end if;
select * into v_o from homehelp_private.booking_offers where id=target and worker_id=uid;if not found then raise exception 'Offer not found';end if;
select * into v_b from public.bookings where id=v_o.booking_id for update;
perform 1 from public.worker_applications where user_id=uid for update;
select * into v_o from homehelp_private.booking_offers where id=target for update;
if action='decline' and v_o.state='declined' then return '{"ok":true}'::jsonb;end if;
if action='accept' and v_o.state='accepted' and v_b.worker_id=uid and v_b.status='assigned' then return '{"ok":true}'::jsonb; end if;
if v_o.state<>'pending' or v_o.expires_at<=clock_timestamp() or v_b.status<>'requested' or v_b.starts_at is distinct from v_o.starts_at then raise exception 'Offer no longer available';end if;
if action='decline' then update homehelp_private.booking_offers set state='declined',responded_at=now() where id=v_o.id;delete from homehelp_private.dispatch_scan where booking_id=v_b.id;return '{"ok":true}'::jsonb;end if;
st:=greatest(v_b.starts_at,now());
if exists(select 1 from homehelp_private.dispatch_declines where booking_id=v_b.id and worker_id=uid) or not homehelp_private.offer_eligible(v_b,uid,st) then raise exception 'Availability changed; refresh your offers';end if;
select floor(v_b.total_paise::numeric*share_bps/10000)::int into pay from public.professional_pay_rules where zone_id=v_b.zone_id and service_slug=v_b.service_slug and enabled for share;
if pay is distinct from v_o.earning_paise then raise exception 'Compensation changed; request a fresh offer';end if;
update homehelp_private.booking_offers set state='accepted',responded_at=now() where id=v_o.id;
insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method,accepted_at) values(v_b.id,uid,v_o.distance_metres,v_o.method,clock_timestamp());
update public.bookings set worker_id=uid,status='assigned',starts_at=st where id=v_b.id;
insert into public.booking_events(booking_id,event,actor) values(v_b.id,'worker_accepted',uid);
return '{"ok":true}'::jsonb;end;$$;

create function homehelp_private.booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; result jsonb; zone uuid; metres_value int; w public.worker_applications%rowtype;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='customer' then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.starts_at desc),'[]'::jsonb) into result from (
   select b.id,b.service_slug,b.starts_at,b.minutes,b.mode,b.total_paise,z.city,z.pincode,
   case when b.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else b.status end as status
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
revoke all on function homehelp_private.booking_sync(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.booking_sync(text,jsonb) to authenticated;
create function public.homehelp_booking_sync(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.booking_sync(action,payload)$$;
revoke all on function public.homehelp_booking_sync(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_booking_sync(text,jsonb) to authenticated;
