-- Private identity documents, audited worker holds and manual settlement reconciliation.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('homehelp-kyc','homehelp-kyc',false,5242880,array['image/jpeg','image/png']);
create policy homehelp_kyc_upload on storage.objects for insert to authenticated with check(bucket_id='homehelp-kyc' and (storage.foldername(name))[1]=(select auth.uid())::text and name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.](jpg|png)$' and exists(select 1 from public.worker_applications w where w.user_id=(select auth.uid()) and w.status='pending'));
create policy homehelp_kyc_read on storage.objects for select to authenticated using(bucket_id='homehelp-kyc' and ((storage.foldername(name))[1]=(select auth.uid())::text or (select homehelp_private.current_role())='super_admin'));
create table homehelp_private.kyc_reviews(path text primary key,worker_id uuid not null references auth.users(id),decision text not null check(decision in ('approved','rejected')),reason text not null check(length(reason) between 3 and 500),actor uuid not null references auth.users(id),reviewed_at timestamptz not null default now());
create table homehelp_private.worker_holds(worker_id uuid primary key references auth.users(id),reason text not null check(length(reason) between 3 and 500),actor uuid not null references auth.users(id),created_at timestamptz not null default now());
create table homehelp_private.settlement_records(booking_id uuid primary key references public.professional_earnings(booking_id),worker_id uuid not null references auth.users(id),amount_paise bigint not null check(amount_paise>=0),reference text not null unique check(length(reference) between 5 and 100),actor uuid not null references auth.users(id),paid_at timestamptz not null default now());
create table homehelp_private.lifecycle_events(id bigint generated always as identity primary key,worker_id uuid not null references auth.users(id),kind text not null,message text not null,created_at timestamptz not null default now(),read_at timestamptz);
create index lifecycle_events_worker_idx on homehelp_private.lifecycle_events(worker_id,id desc);
alter table homehelp_private.kyc_reviews enable row level security;
alter table homehelp_private.worker_holds enable row level security;
alter table homehelp_private.settlement_records enable row level security;
alter table homehelp_private.lifecycle_events enable row level security;
revoke all on homehelp_private.kyc_reviews,homehelp_private.worker_holds,homehelp_private.settlement_records,homehelp_private.lifecycle_events from public,anon,authenticated;
create function homehelp_private.guard_worker_hold() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status<>'rejected' and exists(select 1 from homehelp_private.worker_holds h where h.worker_id=new.user_id) then raise exception 'Worker suspended; reinstate through the workforce controls';end if;
 return new;
end;$$;
revoke all on function homehelp_private.guard_worker_hold() from public,anon,authenticated;
create trigger worker_hold_guard before update on public.worker_applications for each row execute function homehelp_private.guard_worker_hold();
create function homehelp_private.guard_paid_incentive() returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform 1 from public.professional_earnings e where e.booking_id=new.booking_id for update;
 if exists(select 1 from homehelp_private.settlement_records s where s.booking_id=new.booking_id) then raise exception 'Visit already settled; use a separately audited adjustment';end if;
 return new;
end;$$;
revoke all on function homehelp_private.guard_paid_incentive() from public,anon,authenticated;
create trigger paid_incentive_guard before insert or update on homehelp_private.worker_incentives for each row execute function homehelp_private.guard_paid_incentive();
create function homehelp_private.lifecycle_notice() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='booking_offers' then
  if new.state='pending' then insert into homehelp_private.lifecycle_events(worker_id,kind,message) values(new.worker_id,'offer','New visit offer. Open Jobs to review availability and respond.');end if;
 elsif new.status is distinct from old.status then
  insert into homehelp_private.lifecycle_events(worker_id,kind,message) values(new.user_id,'application',case when new.status='approved' then 'Your professional application is approved.' when new.status='pending' then 'Your professional application is under review.' else 'Your professional access is unavailable. Contact support.' end);
 end if;
 return new;
end;$$;
revoke all on function homehelp_private.lifecycle_notice() from public,anon,authenticated;
create trigger lifecycle_offer_notice after insert on homehelp_private.booking_offers for each row execute function homehelp_private.lifecycle_notice();
create trigger lifecycle_application_notice after update of status on public.worker_applications for each row execute function homehelp_private.lifecycle_notice();
create function homehelp_private.partner_control(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; doc text; reason text; decision text; result jsonb; earning public.professional_earnings%rowtype; amount bigint; ref text;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=homehelp_private.current_role();
 if action='my_status' then
  select jsonb_build_object('suspended',exists(select 1 from homehelp_private.worker_holds h where h.worker_id=uid),'documents',coalesce((select jsonb_agg(to_jsonb(x)) from (select o.name as path,o.created_at,coalesce(r.decision,'pending') as decision from storage.objects o left join homehelp_private.kyc_reviews r on r.path=o.name where o.bucket_id='homehelp-kyc' and (storage.foldername(o.name))[1]=uid::text order by o.created_at desc limit 25)x),'[]'::jsonb),'payments',coalesce((select jsonb_agg(to_jsonb(x)) from (select e.booking_id,e.earning_paise+coalesce(i.amount_paise,0) as due_paise,s.amount_paise as paid_paise,s.reference,s.paid_at from public.professional_earnings e left join homehelp_private.worker_incentives i on i.booking_id=e.booking_id left join homehelp_private.settlement_records s on s.booking_id=e.booking_id where e.worker_id=uid order by e.created_at desc limit 50)x),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(x)) from (select id,kind,message,created_at,read_at from homehelp_private.lifecycle_events where worker_id=uid order by id desc limit 30)x),'[]'::jsonb)) into result;return result;
 elsif action='read_notice' then
  update homehelp_private.lifecycle_events set read_at=now() where worker_id=uid and id=(payload->>'id')::bigint and read_at is null;return '{"ok":true}'::jsonb;
 end if;
 if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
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
revoke all on function homehelp_private.partner_control(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.partner_control(text,jsonb) to authenticated;
create function public.homehelp_partner_control(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.partner_control(action,payload)$$;
revoke all on function public.homehelp_partner_control(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_partner_control(text,jsonb) to authenticated;
