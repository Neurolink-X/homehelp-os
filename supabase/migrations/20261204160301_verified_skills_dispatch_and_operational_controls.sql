alter table public.worker_applications add column verified_skills text[] not null default '{}';
create table public.booking_reviews(id uuid primary key default gen_random_uuid(),booking_id uuid not null unique references public.bookings(id),customer_id uuid not null references auth.users(id),rating int not null check(rating between 1 and 5),comment text not null default '' check(length(comment)<=1000),created_at timestamptz not null default now());
alter table public.booking_reviews enable row level security;
revoke all on public.booking_reviews from anon,authenticated;
grant select on public.booking_reviews to authenticated;
create policy review_read on public.booking_reviews for select to authenticated using(customer_id=(select auth.uid()) or (select auth.jwt()->'app_metadata'->>'role') in ('admin','super_admin'));
create index review_customer on public.booking_reviews(customer_id);
create index booking_dispatch_queue on public.bookings(starts_at,id) where status='requested';
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; begin
 for b in select * from public.bookings where status='requested' and starts_at between now()-interval '30 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 candidate:=null;
 select w.user_id into candidate from public.worker_applications w
 where w.status='approved' and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; n:=n+1;
 end if; end if;
 end loop; return n;
end; $function$;
CREATE OR REPLACE FUNCTION homehelp_private.operation(action text, target uuid DEFAULT NULL::uuid, value text DEFAULT NULL::text, payload jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); role text:=coalesce(auth.jwt()->'app_metadata'->>'role',''); b public.bookings%rowtype; w public.worker_applications%rowtype; z uuid; skills text[]; st timestamptz; en timestamptz; result jsonb;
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
 select array(select distinct jsonb_array_elements_text(coalesce(payload->'skills','[]'::jsonb))) into skills;
 if cardinality(skills)=0 or exists(select 1 from unnest(skills) x where not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Select verified service skills'; end if;
 update public.worker_applications set status='approved',verified_skills=skills where id=target;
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
end; $function$;
