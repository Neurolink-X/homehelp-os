CREATE OR REPLACE FUNCTION homehelp_private.operation(action text, target uuid DEFAULT NULL::uuid, value text DEFAULT NULL::text, payload jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); role text:=coalesce(auth.jwt()->'app_metadata'->>'role',''); b public.bookings%rowtype; w public.worker_applications%rowtype; z uuid; v_skills text[]; st timestamptz; en timestamptz; result jsonb;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 select coalesce(raw_app_meta_data->>'role','') into role from auth.users where id=uid;
 if not found then raise exception 'Account not found'; end if;
 if action in ('cancel','reschedule','stop_repeat','advance','release_assignment') then
 select * into b from public.bookings where id=target for update;
 if not found then raise exception 'Booking not found'; end if;
 if action='release_assignment' then
 if role not in ('admin','super_admin') then raise exception 'Admin permission required'; end if;
 if b.status<>'assigned' then raise exception 'Only an assigned booking can be released'; end if;
 update public.bookings set status='requested',worker_id=null where id=target;
 elsif action='advance' then
 if b.worker_id is distinct from uid or not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Assigned professional required'; end if;
 if not ((b.status='assigned' and value='en_route') or (b.status='en_route' and value='in_progress') or (b.status='in_progress' and value='completed')) then raise exception 'Invalid status transition'; end if;
 update public.bookings set status=value where id=target;
 elsif b.customer_id is distinct from uid and role not in ('admin','super_admin') then raise exception 'Not authorized';
 elsif action='stop_repeat' then
 update public.bookings set repeat_enabled=false where id=coalesce(b.series_id,b.id) and mode='recurring';
 update public.bookings set status='cancelled',repeat_enabled=false where series_id=coalesce(b.series_id,b.id) and status in ('requested','assigned') and starts_at>now();
 elsif b.status not in ('requested','assigned') then raise exception 'Booking can no longer be changed';
 elsif action='cancel' then
 update public.bookings set status='cancelled',repeat_enabled=false where id=target;
 elsif action='reschedule' then
 st:=value::timestamptz;
 if st<now()+interval '15 minutes' or st>now()+interval '90 days' then raise exception 'Choose a time between 15 minutes and 90 days ahead'; end if;
 update public.bookings set starts_at=st,status='requested',worker_id=null where id=target;
 end if;
 elsif action='availability' then
 if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Professional approval required'; end if;
 z:=(payload->>'zone_id')::uuid; st:=(payload->>'from')::timestamptz; en:=(payload->>'until')::timestamptz;
 if st<now()-interval '5 minutes' or en<=st or en>st+interval '12 hours' or st>now()+interval '30 days' or not exists(select 1 from public.zones where id=z and enabled) then raise exception 'Invalid availability slot'; end if;
 insert into public.professional_slots(worker_id,zone_id,available_from,available_until) values(uid,z,st,en);
 elsif action='remove_slot' then
 if exists(select 1 from public.professional_slots s join public.bookings j on j.worker_id=s.worker_id and j.zone_id=s.zone_id where s.id=target and s.worker_id=uid and j.status in ('assigned','en_route','in_progress') and j.starts_at<s.available_until and j.starts_at+make_interval(mins=>j.minutes)>s.available_from) then raise exception 'Slot has an assigned visit'; end if;
 delete from public.professional_slots where id=target and worker_id=uid;
 elsif action in ('approve_worker','reject_worker','resolve_ticket') then
 if role not in ('admin','super_admin') then raise exception 'Admin permission required'; end if;
 if action='resolve_ticket' then update public.support_tickets set status='resolved' where id=target;
 elsif action='approve_worker' then
 select array(select distinct jsonb_array_elements_text(coalesce(payload->'skills','[]'::jsonb))) into v_skills;
 if cardinality(v_skills)=0 or exists(select 1 from unnest(v_skills) x where not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Select verified service skills'; end if;
 update public.worker_applications set status='approved',verified_skills=v_skills where id=target;
 else
 if exists(select 1 from public.bookings j join public.worker_applications w on w.user_id=j.worker_id where w.id=target and j.status in ('en_route','in_progress')) then raise exception 'Professional has a visit in progress'; end if;
 update public.bookings set status='requested',worker_id=null where worker_id=(select user_id from public.worker_applications where id=target) and status='assigned';
 update public.worker_applications set status='rejected',verified_skills='{}' where id=target; end if;
 elsif action='review' then
 select * into b from public.bookings where id=target;
 if not found or b.customer_id is distinct from uid or b.status<>'completed' then raise exception 'Completed own visit required'; end if;
 insert into public.booking_reviews(booking_id,customer_id,rating,comment) values(target,uid,(payload->>'rating')::int,coalesce(payload->>'comment',''));
 elsif action='set_rate' then
 if role<>'super_admin' then raise exception 'Super admin permission required'; end if;
 if (payload->>'paise')::integer not between 1 and 1000000 then raise exception 'Invalid hourly rate'; end if;
 update public.services set hourly_rate_paise=(payload->>'paise')::integer where slug=value;
 elsif action='set_zone' then
 if role<>'super_admin' then raise exception 'Super admin permission required'; end if;
 insert into public.zones(city,pincode,enabled) values(trim(payload->>'city'),payload->>'pincode',(payload->>'enabled')::boolean)
 on conflict(pincode) do update set city=excluded.city,enabled=excluded.enabled;
 else raise exception 'Unknown operation'; end if;
 return jsonb_build_object('ok',true);
end; $function$
;
