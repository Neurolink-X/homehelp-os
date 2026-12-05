-- REVIEW PROPOSAL ONLY. Convert to a generated migration after isolated DB testing.
-- No production data or existing privilege rules are changed by this repository file.
-- Atomic Super Admin launch operations. Existing direct set_zone remains a legacy
-- bypass until a separate activation-policy migration and compatibility review.
begin;

create or replace function homehelp_private.launch_control(action text, payload jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid := auth.uid();
 zone_ids uuid[];
 zone_id_value uuid;
 service_value text;
 minutes_value int;
 price_value int;
 share_value int;
 enabled_value boolean;
 worker_value uuid;
 start_value timestamptz;
 end_value timestamptz;
 affected int;
begin
 if uid is null or homehelp_private.current_role() is distinct from 'super_admin' then
  raise exception 'Super admin permission required';
 end if;
 if action='capabilities' then
  return jsonb_build_object('version',1,'atomic_batch',true,'prelaunch_shift',true);
 end if;

 if action='schedule_prelaunch' then
  worker_value := (payload->>'worker_id')::uuid;
  zone_id_value := (payload->>'zone_id')::uuid;
  start_value := (payload->>'from')::timestamptz;
  end_value := (payload->>'until')::timestamptz;
  if worker_value is null or zone_id_value is null or start_value is null or end_value is null
    or start_value<now() or start_value>now()+interval '30 days'
    or end_value<=start_value or end_value>start_value+interval '12 hours' then
   raise exception 'Invalid shift';
  end if;
  perform 1 from public.zones z where z.id=zone_id_value for update;
  if not found then raise exception 'Locality does not exist';end if;
  perform 1 from public.worker_applications w where w.user_id=worker_value
   and w.status='approved' and w.kyc_verified and w.training_verified
   and w.training_passed_at is not null and cardinality(w.verified_skills)>0 for update;
  if not found then raise exception 'Approved professional required';end if;
  insert into public.professional_slots(worker_id,zone_id,available_from,available_until)
   values(worker_value,zone_id_value,start_value,end_value);
  insert into public.operations_audit(actor,action,target) values(uid,'launch_schedule_prelaunch',zone_id_value);
  return jsonb_build_object('ok',true,'affected',1);
 end if;

 if action not in ('tariff','compensation','coverage') then raise exception 'Unknown launch action';end if;
 if jsonb_typeof(payload->'zone_ids') is distinct from 'array' then raise exception 'Select localities';end if;
 if jsonb_array_length(payload->'zone_ids') not between 1 and 50 then raise exception 'Select 1 to 50 localities';end if;
 select array_agg(distinct x::uuid order by x::uuid) into zone_ids
  from jsonb_array_elements_text(payload->'zone_ids') x;
 if array_position(zone_ids,null) is not null or cardinality(zone_ids)<>jsonb_array_length(payload->'zone_ids') then
  raise exception 'Invalid locality selection';
 end if;
 -- Stable lock order protects overlapping batches and the existing set_tariff RPC.
 perform z.id from public.zones z where z.id=any(zone_ids) order by z.id for update;
 get diagnostics affected=row_count;
 if affected<>cardinality(zone_ids) then raise exception 'Locality does not exist';end if;
 if jsonb_typeof(payload->'enabled') is distinct from 'boolean' then raise exception 'Invalid enabled state';end if;
 enabled_value := (payload->>'enabled')::boolean;

 if action='tariff' then
  service_value := payload->>'service_slug';
  minutes_value := (payload->>'minutes')::int;
  price_value := (payload->>'price_paise')::int;
  if service_value is null or minutes_value is null or minutes_value not in (30,60,90,120,180) then raise exception 'Invalid tariff';end if;
  if coalesce(payload->>'intent','') not in ('draft','publish','disable') then raise exception 'Invalid tariff intent';end if;
  if (payload->>'intent'='publish') is distinct from enabled_value then raise exception 'Invalid tariff intent';end if;
  foreach zone_id_value in array zone_ids loop
   if payload->>'intent'='draft' and exists(select 1 from public.service_prices p
      where p.zone_id=zone_id_value and p.service_slug=service_value and p.minutes=minutes_value and p.enabled) then
    raise exception 'Published tariff cannot be overwritten by a draft';
   end if;
   if payload->>'intent'='disable' then
    select p.price_paise into price_value from public.service_prices p
     where p.zone_id=zone_id_value and p.service_slug=service_value and p.minutes=minutes_value;
    if not found then raise exception 'Existing tariff required';end if;
   end if;
   if price_value is null or price_value not between 1 and 1000000 then raise exception 'Invalid tariff';end if;
   perform homehelp_private.set_tariff(zone_id_value,service_value,minutes_value,price_value,enabled_value);
  end loop;
 elsif action='compensation' then
  service_value := payload->>'service_slug';
  share_value := (payload->>'share_bps')::int;
  if not exists(select 1 from public.services s where s.slug=service_value and s.active) then raise exception 'Active service required';end if;
  foreach zone_id_value in array zone_ids loop
   if not enabled_value then
    select p.share_bps into share_value from public.professional_pay_rules p
      where p.zone_id=zone_id_value and p.service_slug=service_value for update;
    if not found then raise exception 'Existing compensation rule required';end if;
   end if;
   if share_value is null or share_value not between 1 and 10000 then raise exception 'Invalid compensation';end if;
   perform public.homehelp_workspace('set_pay_rule',jsonb_build_object('zone_id',zone_id_value,'service_slug',service_value,'share_bps',share_value,'enabled',enabled_value));
  end loop;
 else
  if enabled_value then
   foreach zone_id_value in array zone_ids loop
    -- Check launch readiness at activation, not ongoing availability or a future SLA.
    if not exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug and s.active where p.zone_id=zone_id_value and p.enabled) then
     raise exception 'Locality requires a published tariff';
    end if;
    if exists(
     select 1 from public.service_prices p join public.services s on s.slug=p.service_slug and s.active
     where p.zone_id=zone_id_value and p.enabled and (
      not exists(select 1 from public.professional_pay_rules pay where pay.zone_id=p.zone_id and pay.service_slug=p.service_slug and pay.enabled and pay.share_bps>0)
      or not exists(select 1 from public.professional_slots slot join public.worker_applications w on w.user_id=slot.worker_id
       where slot.zone_id=p.zone_id and w.status='approved' and w.kyc_verified and w.training_verified and w.training_passed_at is not null
       and w.verified_skills @> array[p.service_slug]
       and slot.available_from<now()+interval '7 days'
       and slot.available_until>=greatest(slot.available_from,now())+make_interval(mins=>p.minutes)
       and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(slot.available_from,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave'))
      )
     )
    ) then raise exception 'Locality launch readiness failed';end if;
   end loop;
  end if;
  update public.zones z set enabled=enabled_value where z.id=any(zone_ids);
  insert into public.operations_audit(actor,action,target)
   select uid,case when enabled_value then 'launch_enable_zone' else 'launch_disable_zone' end,x from unnest(zone_ids) x;
 end if;
 return jsonb_build_object('ok',true,'affected',cardinality(zone_ids));
end;
$$;
revoke all on function homehelp_private.launch_control(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.launch_control(text,jsonb) to authenticated;
create or replace function public.homehelp_launch_control(action text,payload jsonb default '{}'::jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select homehelp_private.launch_control(action,payload)
$$;
revoke all on function public.homehelp_launch_control(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_launch_control(text,jsonb) to authenticated;

commit;
