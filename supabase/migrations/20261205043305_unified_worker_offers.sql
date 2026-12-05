create table homehelp_private.booking_offers(
 id uuid primary key default gen_random_uuid(),booking_id uuid not null references public.bookings(id) on delete cascade,worker_id uuid not null references auth.users(id),starts_at timestamptz not null,expires_at timestamptz not null,earning_paise int not null check(earning_paise>=0),state text not null default 'pending' check(state in ('pending','accepted','declined','expired','withdrawn')),created_at timestamptz not null default now(),responded_at timestamptz);
alter table homehelp_private.booking_offers add column distance_metres integer, add column method text not null check(method in ('same_pin','configured_distance','declared_service_zone'));
alter table homehelp_private.booking_offers enable row level security;
create index booking_offers_worker_idx on homehelp_private.booking_offers(worker_id);
create index booking_offers_expiry_idx on homehelp_private.booking_offers(expires_at) where state='pending';
revoke all on homehelp_private.booking_offers from public,anon,authenticated;
create unique index pending_booking_offer on homehelp_private.booking_offers(booking_id) where state='pending';
create unique index pending_worker_offer on homehelp_private.booking_offers(worker_id) where state='pending';
create index offer_history_lookup on homehelp_private.booking_offers(booking_id,worker_id,starts_at);
create function homehelp_private.offer_eligible(b public.bookings,w uuid,st timestamptz) returns boolean language sql stable set search_path='' as $$
select exists(select 1 from public.worker_applications a where a.user_id=w and a.status='approved' and a.kyc_verified and a.training_verified
and a.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end)
and not exists(select 1 from homehelp_private.worker_base_zones base where base.worker_id=w and base.zone_id<>b.zone_id and not exists(select 1 from homehelp_private.locality_distances r where r.zone_a=least(base.zone_id,b.zone_id) and r.zone_b=greatest(base.zone_id,b.zone_id) and r.metres<=base.max_metres))
and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled)
and exists(select 1 from public.services s where s.slug=b.service_slug and s.active)
and exists(select 1 from public.professional_pay_rules p where p.zone_id=b.zone_id and p.service_slug=b.service_slug and p.enabled)
and not exists(select 1 from homehelp_private.attendance x where x.worker_id=w and x.work_date=(st at time zone 'Asia/Kolkata')::date and x.status in ('absent','leave'))
and exists(select 1 from public.professional_slots s where s.worker_id=w and s.zone_id=b.zone_id and s.available_from<=st and s.available_until>=st+make_interval(mins=>b.minutes))
and not exists(select 1 from public.bookings j where j.worker_id=w and j.id<>b.id and j.status in ('assigned','en_route','in_progress') and (j.status in ('en_route','in_progress') or tstzrange(j.starts_at,j.starts_at+make_interval(mins=>j.minutes),'[)') && tstzrange(st,st+make_interval(mins=>b.minutes),'[)'))))
$$;
revoke all on function homehelp_private.offer_eligible(public.bookings,uuid,timestamptz) from public,anon,authenticated;
CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; chosen_distance integer; payout integer; begin
 -- Serialize dispatch invocations without blocking a caller; row locks still protect booking updates.
 if not pg_try_advisory_xact_lock(173302,904) then return 0; end if;
 update homehelp_private.booking_offers set state='expired',responded_at=clock_timestamp() where state='pending' and expires_at<=clock_timestamp();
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

create function homehelp_private.withdraw_stale_offer() returns trigger language plpgsql security definer set search_path='' as $$
begin if new.status<>'requested' or new.starts_at is distinct from old.starts_at or new.zone_id is distinct from old.zone_id or new.minutes is distinct from old.minutes then update homehelp_private.booking_offers set state='withdrawn',responded_at=now() where booking_id=new.id and state='pending';end if;return new;end;$$;
revoke all on function homehelp_private.withdraw_stale_offer() from public,anon,authenticated;
create trigger withdraw_stale_offer after update on public.bookings for each row execute function homehelp_private.withdraw_stale_offer();
create function homehelp_private.worker_offer(action text,target uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();v_o homehelp_private.booking_offers%rowtype;v_b public.bookings%rowtype;v jsonb;st timestamptz;pay int;
begin
if uid is null then raise exception 'Authentication required';end if;
if action='customer_list' then
 return coalesce((select jsonb_agg(to_jsonb(x)) from (select j.id,j.service_slug,j.starts_at,case when j.status='assigned' and coalesce(a.accepted,true) then 'worker_accepted' else j.status end as status from public.bookings j left join lateral (select accepted_at is not null as accepted from homehelp_private.dispatch_attempts d where d.booking_id=j.id and d.worker_id=j.worker_id order by d.id desc limit 1) a on true where j.customer_id=uid and j.status in ('requested','assigned','en_route','in_progress','expired') order by j.starts_at limit 30) x),'[]'::jsonb);
end if;
if action='admin_list' then
if homehelp_private.current_role() not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select o.id,o.booking_id,o.state,o.expires_at,b.service_slug,z.city,z.pincode,w.full_name from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id join public.worker_applications w on w.user_id=o.worker_id order by o.created_at desc limit 100)x;return v;
end if;
if not exists(select 1 from public.worker_applications where user_id=uid and status='approved' and kyc_verified and training_verified) then raise exception 'Verified professional required';end if;
if action='list' then
select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select o.id,b.service_slug,b.minutes,b.starts_at,b.task_slugs,z.city,z.pincode,o.expires_at,o.earning_paise from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id where o.worker_id=uid and o.state='pending' and o.expires_at>now() and b.status='requested' order by o.created_at)x;return v;end if;
if action not in ('accept','decline','release') then raise exception 'Unknown offer action';end if;
if action='release' then select * into v_b from public.bookings where id=target for update;
if not found or v_b.worker_id is distinct from uid or v_b.status<>'assigned' then raise exception 'Only your accepted unstarted visit can be released';end if;
update public.bookings set status='requested',worker_id=null where id=v_b.id;return '{"ok":true}'::jsonb;end if;
select * into v_o from homehelp_private.booking_offers where id=target and worker_id=uid;if not found then raise exception 'Offer not found';end if;
select * into v_b from public.bookings where id=v_o.booking_id for update;
perform 1 from public.worker_applications where user_id=uid for update;
select * into v_o from homehelp_private.booking_offers where id=target for update;
if action='accept' and v_o.state='accepted' and v_b.worker_id=uid and v_b.status='assigned' then return '{"ok":true}'::jsonb; end if;
if v_o.state<>'pending' or v_o.expires_at<=clock_timestamp() or v_b.status<>'requested' or v_b.starts_at is distinct from v_o.starts_at then raise exception 'Offer no longer available';end if;
if action='decline' then update homehelp_private.booking_offers set state='declined',responded_at=now() where id=v_o.id;return '{"ok":true}'::jsonb;end if;
st:=greatest(v_b.starts_at,now());
if exists(select 1 from homehelp_private.dispatch_declines where booking_id=v_b.id and worker_id=uid) or not homehelp_private.offer_eligible(v_b,uid,st) then raise exception 'Availability changed; refresh your offers';end if;
select floor(v_b.total_paise::numeric*share_bps/10000)::int into pay from public.professional_pay_rules where zone_id=v_b.zone_id and service_slug=v_b.service_slug and enabled for share;
if pay is distinct from v_o.earning_paise then raise exception 'Compensation changed; request a fresh offer';end if;
update homehelp_private.booking_offers set state='accepted',responded_at=now() where id=v_o.id;
insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method,accepted_at) values(v_b.id,uid,v_o.distance_metres,v_o.method,clock_timestamp());
update public.bookings set worker_id=uid,status='assigned',starts_at=st where id=v_b.id;
insert into public.booking_events(booking_id,event,actor) values(v_b.id,'worker_accepted',uid);
return '{"ok":true}'::jsonb;end;$$;
revoke all on function homehelp_private.worker_offer(text,uuid) from public,anon,authenticated;
grant execute on function homehelp_private.worker_offer(text,uuid) to authenticated;
create function public.homehelp_worker_offer(action text,target uuid default null) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.worker_offer(action,target)$$;
revoke all on function public.homehelp_worker_offer(text,uuid) from public,anon,authenticated;
grant execute on function public.homehelp_worker_offer(text,uuid) to authenticated;
