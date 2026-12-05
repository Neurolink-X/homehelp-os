-- Restrict all new assignments to registered city and a verified locality radius.
-- Same PIN without mapped road distance is a declared service area, not a measured GPS distance.
update homehelp_private.worker_base_zones set max_metres=5000 where max_metres>5000;
alter table homehelp_private.worker_base_zones drop constraint worker_base_zones_max_metres_check;
alter table homehelp_private.worker_base_zones add constraint worker_base_zones_max_metres_check check(max_metres between 100 and 5000);
create function homehelp_private.locality_allowed(w uuid,z uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.worker_applications a join public.zones dest on dest.id=z and dest.enabled where a.user_id=w and a.status='approved' and lower(trim(a.city))=lower(trim(dest.city)) and
 (not exists(select 1 from homehelp_private.worker_base_zones b where b.worker_id=w) or exists(select 1 from homehelp_private.worker_base_zones b join public.zones base on base.id=b.zone_id and base.enabled and lower(trim(base.city))=lower(trim(dest.city)) where b.worker_id=w and (b.zone_id=z or exists(select 1 from homehelp_private.locality_distances d where d.zone_a=least(b.zone_id,z) and d.zone_b=greatest(b.zone_id,z) and d.metres<=least(5000,b.max_metres))))))
$$;
revoke all on function homehelp_private.locality_allowed(uuid,uuid) from public,anon,authenticated;
-- Keep existing skills, shifts, attendance, overlap and compensation rules.
alter function homehelp_private.offer_eligible(public.bookings,uuid,timestamptz) rename to offer_eligible_prior;
create function homehelp_private.offer_eligible(b public.bookings,w uuid,st timestamptz) returns boolean language sql stable set search_path='' as $$
 select homehelp_private.locality_allowed(w,b.zone_id) and homehelp_private.offer_eligible_prior(b,w,st)
$$;
revoke all on function homehelp_private.offer_eligible(public.bookings,uuid,timestamptz) from public,anon,authenticated;
create function homehelp_private.guard_base_city() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.worker_applications w join public.zones z on z.id=new.zone_id and z.enabled where w.user_id=new.worker_id and w.status='approved' and lower(trim(w.city))=lower(trim(z.city))) then raise exception 'Choose a work area in your registered city';end if;return new;
end;$$;
revoke all on function homehelp_private.guard_base_city() from public,anon,authenticated;
create trigger homehelp_base_city before insert or update on homehelp_private.worker_base_zones for each row execute function homehelp_private.guard_base_city();
create function homehelp_private.guard_assignment_locality() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status='assigned' and new.worker_id is not null and (old.status is distinct from new.status or old.worker_id is distinct from new.worker_id or old.zone_id is distinct from new.zone_id) and not homehelp_private.locality_allowed(new.worker_id,new.zone_id) then raise exception 'Professional is outside the permitted service area';end if;return new;
end;$$;
revoke all on function homehelp_private.guard_assignment_locality() from public,anon,authenticated;
create trigger homehelp_assignment_locality before update on public.bookings for each row execute function homehelp_private.guard_assignment_locality();
update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() from public.bookings b where b.id=o.booking_id and o.state='pending' and not homehelp_private.locality_allowed(o.worker_id,b.zone_id);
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
select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select o.id,b.service_slug,b.minutes,b.starts_at,b.task_slugs,z.city,z.pincode,o.expires_at,o.earning_paise from homehelp_private.booking_offers o join public.bookings b on b.id=o.booking_id join public.zones z on z.id=b.zone_id where o.worker_id=uid and o.state='pending' and o.expires_at>now() and b.status='requested' and homehelp_private.offer_eligible(b,uid,greatest(b.starts_at,now())) order by o.created_at)x;return v;end if;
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
-- Administrators may review identity documents, but suspensions and settlements remain Super Admin only.
alter policy homehelp_kyc_read on storage.objects using(bucket_id='homehelp-kyc' and ((storage.foldername(name))[1]=(select auth.uid())::text or (select homehelp_private.current_role()) in ('admin','super_admin')));
create or replace function homehelp_private.partner_control(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; doc text; reason text; decision text; result jsonb; earning public.professional_earnings%rowtype; amount bigint; ref text;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=homehelp_private.current_role();
 if action='my_status' then
  select jsonb_build_object('suspended',exists(select 1 from homehelp_private.worker_holds h where h.worker_id=uid),'documents',coalesce((select jsonb_agg(to_jsonb(x)) from (select o.name as path,o.created_at,coalesce(r.decision,'pending') as decision from storage.objects o left join homehelp_private.kyc_reviews r on r.path=o.name where o.bucket_id='homehelp-kyc' and (storage.foldername(o.name))[1]=uid::text order by o.created_at desc limit 25)x),'[]'::jsonb),'payments',coalesce((select jsonb_agg(to_jsonb(x)) from (select e.booking_id,e.earning_paise+coalesce(i.amount_paise,0) as due_paise,s.amount_paise as paid_paise,s.reference,s.paid_at from public.professional_earnings e left join homehelp_private.worker_incentives i on i.booking_id=e.booking_id left join homehelp_private.settlement_records s on s.booking_id=e.booking_id where e.worker_id=uid order by e.created_at desc limit 50)x),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(x)) from (select id,kind,message,created_at,read_at from homehelp_private.lifecycle_events where worker_id=uid order by id desc limit 30)x),'[]'::jsonb)) into result;return result;
 elsif action='read_notice' then
  update homehelp_private.lifecycle_events set read_at=now() where worker_id=uid and id=(payload->>'id')::bigint and read_at is null;return '{"ok":true}'::jsonb;
 end if;
 if ar not in ('admin','super_admin') or (ar<>'super_admin' and action not in ('workers','documents','review_document')) then raise exception 'Authorized staff permission required';end if;
 target:=nullif(payload->>'worker_id','')::uuid;reason:=trim(coalesce(payload->>'reason',''));
 if action='workers' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,w.status,h.reason as hold_reason from public.worker_applications w left join homehelp_private.worker_holds h on h.worker_id=w.user_id where position(lower(left(coalesce(payload->>'query',''),100)) in lower(w.full_name||' '||w.city))>0 order by w.created_at desc limit 100)x;return result;
 elsif action='documents' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select o.name as path,o.created_at,coalesce(r.decision,'pending') as decision,r.reason from storage.objects o left join homehelp_private.kyc_reviews r on r.path=o.name where o.bucket_id='homehelp-kyc' and (storage.foldername(o.name))[1]=target::text order by o.created_at desc limit 25)x;return result;
 elsif action='review_document' then
  doc:=payload->>'path';decision:=payload->>'decision';
  if decision is null or decision not in ('approved','rejected') or length(reason) not between 3 and 500 or not exists(select 1 from storage.objects o where o.bucket_id='homehelp-kyc' and o.name=doc and (storage.foldername(o.name))[1]=target::text) then raise exception 'Valid document and review reason required';end if;
  insert into homehelp_private.kyc_reviews values(doc,target,decision,reason,uid,now()) on conflict(path) do update set decision=excluded.decision,reason=excluded.reason,actor=excluded.actor,reviewed_at=now();
  insert into homehelp_private.lifecycle_events(worker_id,kind,message) values(target,'kyc','Identity document reviewed: '||decision||'. Open Profile for details.');
 elsif action='suspend' then
  if length(reason) not between 3 and 500 then raise exception 'Reason required';end if;
  perform 1 from public.worker_applications w where w.user_id=target and w.status='approved' for update;
  if not found then raise exception 'Approved worker required';end if;
  if exists(select 1 from public.bookings b where b.worker_id=target and b.status in ('en_route','in_progress')) then raise exception 'Resolve active visit before suspension';end if;
  insert into homehelp_private.worker_holds values(target,reason,uid,now());
  update public.worker_applications set status='rejected',verified_skills='{}' where user_id=target;
  update homehelp_private.booking_offers set state='withdrawn',responded_at=now() where worker_id=target and state in ('pending','accepted') and booking_id in (select id from public.bookings where status in ('requested','assigned'));
  update public.bookings set status='requested',worker_id=null where worker_id=target and status='assigned';
  delete from public.professional_slots where worker_id=target and available_until>now();
 elsif action='reinstate' then
  if length(reason) not between 3 and 500 then raise exception 'Reason required';end if;
  perform 1 from public.worker_applications w where w.user_id=target for update;
  delete from homehelp_private.worker_holds where worker_id=target;
  if not found then raise exception 'Suspended worker required';end if;
  update public.worker_applications set status='pending',kyc_verified=false,training_verified=false,training_passed_at=null,verified_skills='{}' where user_id=target;
 elsif action='settlements' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select e.booking_id,e.worker_id,w.full_name,e.earning_paise+coalesce(i.amount_paise,0) as due_paise,s.amount_paise as paid_paise,s.reference,s.paid_at from public.professional_earnings e join public.worker_applications w on w.user_id=e.worker_id left join homehelp_private.worker_incentives i on i.booking_id=e.booking_id left join homehelp_private.settlement_records s on s.booking_id=e.booking_id order by (s.booking_id is not null),e.created_at desc limit 100)x;return result;
 elsif action='record_payment' then
  ref:=trim(coalesce(payload->>'reference',''));
  if coalesce((payload->>'confirmed')::boolean,false) is not true or length(ref) not between 5 and 100 then raise exception 'Confirm external payment and enter transfer reference';end if;
  select * into earning from public.professional_earnings where booking_id=(payload->>'booking_id')::uuid for update;
  if not found then raise exception 'Completed visit earnings required';end if;
  target:=earning.worker_id;
  select earning.earning_paise+coalesce((select i.amount_paise from homehelp_private.worker_incentives i where i.booking_id=earning.booking_id),0) into amount;
  if amount<=0 or (payload->>'amount_paise')::bigint is distinct from amount then raise exception 'Settlement amount changed; refresh';end if;
  insert into homehelp_private.settlement_records values(earning.booking_id,target,amount,ref,uid,now());
  insert into homehelp_private.lifecycle_events(worker_id,kind,message) values(target,'settlement','An external payment has been recorded. Review your earnings and payment reference.');
 else raise exception 'Unknown partner control action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'partner_'||action,target);
 return '{"ok":true}'::jsonb;
end;$$;

-- Digital identity upload does not automatically grant approval. If submitted, at least one document must be approved before the manual KYC flag is set.
create function homehelp_private.guard_document_review() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.kyc_verified and not old.kyc_verified and exists(select 1 from storage.objects o where o.bucket_id='homehelp-kyc' and (storage.foldername(o.name))[1]=new.user_id::text) and not exists(select 1 from homehelp_private.kyc_reviews r where r.worker_id=new.user_id and r.decision='approved') then raise exception 'Review the uploaded identity document first';end if;
 return new;
end;$$;
revoke all on function homehelp_private.guard_document_review() from public,anon,authenticated;
create trigger homehelp_document_review before update on public.worker_applications for each row execute function homehelp_private.guard_document_review();
-- Customer collection is separate from professional payouts. No provider callback or automatic payment confirmation.
create table homehelp_private.collection_settings(singleton boolean primary key default true check(singleton),upi_id text not null,recipient text not null,qr_rows text[] not null check(cardinality(qr_rows) between 21 and 177),enabled boolean not null default false);
create table homehelp_private.customer_collections(booking_id uuid primary key references public.bookings(id),customer_id uuid not null references auth.users(id),amount_paise integer not null check(amount_paise>0),method text not null check(method in ('upi','cash')),reference text unique,state text not null check(state in ('submitted','verified','rejected')),created_at timestamptz not null default now(),reviewed_at timestamptz,reviewed_by uuid references auth.users(id),reason text);
alter table homehelp_private.collection_settings enable row level security;
alter table homehelp_private.customer_collections enable row level security;
revoke all on homehelp_private.collection_settings,homehelp_private.customer_collections from public,anon,authenticated;
create function homehelp_private.customer_payment(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text:=homehelp_private.current_role(); target uuid; b public.bookings%rowtype; c homehelp_private.customer_collections%rowtype; ref text; method_name text; decision text; reason_text text; result jsonb;
begin
 if uid is null then raise exception 'Authentication required';end if;
 if action='list' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select b.id,b.total_paise,b.service_slug,b.starts_at,u.email,coalesce(p.full_name,u.raw_user_meta_data->>'full_name') as full_name,c.state,c.method,c.reference,c.reason from public.bookings b join auth.users u on u.id=b.customer_id left join homehelp_private.contact_profiles p on p.user_id=u.id left join homehelp_private.customer_collections c on c.booking_id=b.id where b.status='completed' order by case when c.state='submitted' then 0 when c.state is null then 1 else 2 end,b.starts_at desc limit 100)x;return result;
 end if;
 target:=(payload->>'booking_id')::uuid;
 select * into b from public.bookings where id=target for update;
 if not found or b.status<>'completed' or b.total_paise<=0 then raise exception 'Completed payable visit required';end if;
 select * into c from homehelp_private.customer_collections where booking_id=b.id;
 if action in ('details','submit') then
  if b.customer_id is distinct from uid then raise exception 'Booking ownership required';end if;
  if action='details' then
   select jsonb_build_object('amount_paise',b.total_paise,'state',coalesce(c.state,'unpaid'),'method',c.method,'reference',c.reference,'reason',c.reason,'upi_id',case when s.enabled and coalesce(c.state,'unpaid') in ('unpaid','rejected') then s.upi_id end,'recipient',case when s.enabled and coalesce(c.state,'unpaid') in ('unpaid','rejected') then s.recipient end,'qr_rows',case when s.enabled and coalesce(c.state,'unpaid') in ('unpaid','rejected') then to_jsonb(s.qr_rows) end) into result from (select 1)x left join homehelp_private.collection_settings s on s.singleton;return result;
  end if;
  if not exists(select 1 from homehelp_private.collection_settings where enabled) then raise exception 'Online collection unavailable';end if;
  if c.state in ('submitted','verified') then raise exception 'Payment already submitted or verified';end if;
  ref:=upper(trim(coalesce(payload->>'reference','')));
  if ref !~ '^[A-Z0-9]{8,40}$' then raise exception 'Enter a valid UPI transaction reference';end if;
  insert into homehelp_private.customer_collections(booking_id,customer_id,amount_paise,method,reference,state) values(b.id,uid,b.total_paise,'upi',ref,'submitted') on conflict(booking_id) do update set reference=excluded.reference,state='submitted',method='upi',created_at=now(),reviewed_at=null,reviewed_by=null,reason=null;
  return '{"ok":true}'::jsonb;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action='review' then
  decision:=payload->>'decision';reason_text:=trim(coalesce(payload->>'reason',''));
  if c.state is distinct from 'submitted' or decision is null or decision not in ('verified','rejected') or length(reason_text) not between 3 and 500 or coalesce((payload->>'confirmed')::boolean,false) is not true then raise exception 'Confirm bank review and enter a reason';end if;
  update homehelp_private.customer_collections set state=decision,reviewed_at=now(),reviewed_by=uid,reason=reason_text where booking_id=b.id;
 elsif action='record_cash' then
  reason_text:=trim(coalesce(payload->>'reason',''));
  if c.state in ('verified','submitted') or length(reason_text) not between 3 and 500 or coalesce((payload->>'confirmed')::boolean,false) is not true then raise exception 'Confirm actual cash receipt and enter a reason';end if;
  insert into homehelp_private.customer_collections(booking_id,customer_id,amount_paise,method,state,reviewed_at,reviewed_by,reason) values(b.id,b.customer_id,b.total_paise,'cash','verified',now(),uid,reason_text) on conflict(booking_id) do update set method='cash',reference=null,state='verified',reviewed_at=now(),reviewed_by=uid,reason=reason_text;
 else raise exception 'Unknown payment action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'customer_payment_'||action,b.id);
 return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.customer_payment(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.customer_payment(text,jsonb) to authenticated;
create function public.homehelp_customer_payment(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.customer_payment(action,payload)$$;
revoke all on function public.homehelp_customer_payment(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_customer_payment(text,jsonb) to authenticated;
