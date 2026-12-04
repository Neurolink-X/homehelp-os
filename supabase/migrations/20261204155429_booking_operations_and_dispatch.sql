create schema if not exists homehelp_private;
revoke all on schema homehelp_private from public,anon,authenticated;
grant usage on schema homehelp_private to authenticated;
create table public.professional_slots (
 id uuid primary key default gen_random_uuid(),
 worker_id uuid not null references auth.users(id),
 zone_id uuid not null references public.zones(id),
 available_from timestamptz not null,
 available_until timestamptz not null,
 created_at timestamptz not null default now(),
 check(available_until>available_from)
);
create index slots_lookup on public.professional_slots(zone_id,available_from,available_until);
create index slots_worker on public.professional_slots(worker_id);
alter table public.professional_slots enable row level security;
revoke all on public.professional_slots from anon,authenticated;
grant select on public.professional_slots to authenticated;
create policy slots_read on public.professional_slots for select to authenticated using(worker_id=(select auth.uid()) or (select auth.jwt()->'app_metadata'->>'role') in ('admin','super_admin'));
alter table public.bookings add column series_id uuid references public.bookings(id), add column repeat_enabled boolean not null default true;
create unique index series_occurrence on public.bookings(series_id,starts_at) where series_id is not null;
create table public.booking_events (
 id bigint generated always as identity primary key,
 booking_id uuid not null references public.bookings(id),
 event text not null,
 actor uuid references auth.users(id),
 created_at timestamptz not null default now()
);
create index event_booking on public.booking_events(booking_id);
alter table public.booking_events enable row level security;
revoke all on public.booking_events from anon,authenticated;
grant select on public.booking_events to authenticated;
create policy events_read on public.booking_events for select to authenticated using(exists(select 1 from public.bookings b where b.id=booking_id));
create function homehelp_private.record_event() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op='INSERT' then insert into public.booking_events(booking_id,event,actor) values(new.id,new.status,auth.uid());
 elsif old.status is distinct from new.status then insert into public.booking_events(booking_id,event,actor) values(new.id,new.status,auth.uid());
 elsif old.starts_at is distinct from new.starts_at then insert into public.booking_events(booking_id,event,actor) values(new.id,'rescheduled',auth.uid()); end if;
 return new;
end; $$;
revoke all on function homehelp_private.record_event() from public,anon,authenticated;
create trigger booking_event after insert or update on public.bookings for each row execute function homehelp_private.record_event();
create function homehelp_private.operation(action text, target uuid default null, value text default null, payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); role text:=coalesce(auth.jwt()->'app_metadata'->>'role',''); b public.bookings%rowtype; w public.worker_applications%rowtype; z uuid; st timestamptz; en timestamptz; result jsonb;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 if action in ('cancel','reschedule','stop_repeat','advance') then
 select * into b from public.bookings where id=target for update;
 if not found then raise exception 'Booking not found'; end if;
 if action='advance' then
 if b.worker_id is distinct from uid or not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Assigned professional required'; end if;
 if not ((b.status='assigned' and value='en_route') or (b.status='en_route' and value='in_progress') or (b.status='in_progress' and value='completed')) then raise exception 'Invalid status transition'; end if;
 update public.bookings set status=value where id=target;
 elsif b.customer_id is distinct from uid and role not in ('admin','super_admin') then raise exception 'Not authorized';
 elsif action='stop_repeat' then
 update public.bookings set repeat_enabled=false where id=coalesce(b.series_id,b.id) and mode='recurring';
 elsif b.status not in ('requested','assigned') then raise exception 'Booking can no longer be changed';
 elsif action='cancel' then
 update public.bookings set status='cancelled' where id=target;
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
 delete from public.professional_slots where id=target and worker_id=uid;
 elsif action in ('approve_worker','reject_worker','resolve_ticket') then
 if role not in ('admin','super_admin') then raise exception 'Admin permission required'; end if;
 if action='resolve_ticket' then update public.support_tickets set status='resolved' where id=target;
 else update public.worker_applications set status=case when action='approve_worker' then 'approved' else 'rejected' end where id=target; end if;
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
end; $$;
revoke all on function homehelp_private.operation(text,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.operation(text,uuid,text,jsonb) to authenticated;
create function public.homehelp_operation(action text,target uuid default null,value text default null,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$ select homehelp_private.operation(action,target,value,payload) $$;
revoke all on function public.homehelp_operation(text,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_operation(text,uuid,text,jsonb) to authenticated;
create function homehelp_private.dispatch() returns integer language plpgsql security invoker set search_path='' as $$
declare b public.bookings%rowtype; candidate uuid; n int:=0; begin
 for b in select * from public.bookings where status='requested' and starts_at between now()-interval '5 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 candidate:=null;
 select w.user_id into candidate from public.worker_applications w
 where w.status='approved' and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))
 order by w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; n:=n+1;
 end if; end if;
 end loop; return n;
end; $$;
revoke all on function homehelp_private.dispatch() from public,anon,authenticated;
create function homehelp_private.repeat_visits() returns integer language plpgsql security invoker set search_path='' as $$
declare b public.bookings%rowtype; next_time timestamptz; n int:=0; inserted int; begin
 for b in select * from public.bookings where mode='recurring' and series_id is null and repeat_enabled and status='completed' and recurrence is not null order by id limit 100 for update skip locked loop
 if not exists(select 1 from public.zones where id=b.zone_id and enabled) or not exists(select 1 from public.services where slug=b.service_slug and active and hourly_rate_paise is not null) then continue; end if;
 select greatest(b.starts_at,coalesce(max(starts_at),b.starts_at)) into next_time from public.bookings where series_id=b.id;
 next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end;
 while next_time<now()+interval '15 minutes' loop next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end; end loop;
 if next_time<=now()+interval '24 hours' then
 begin
 insert into public.bookings(customer_id,service_slug,zone_id,mode,starts_at,minutes,address,recurrence,request_key,task_slugs,series_id,repeat_enabled) values(b.customer_id,b.service_slug,b.zone_id,'scheduled',next_time,b.minutes,b.address,null,gen_random_uuid(),b.task_slugs,b.id,false) on conflict do nothing;
 get diagnostics inserted=row_count; n:=n+inserted;
 exception when others then raise warning 'Repeat generation skipped for %',b.id;
 end; end if;
 end loop; return n;
end; $$;
revoke all on function homehelp_private.repeat_visits() from public,anon,authenticated;
