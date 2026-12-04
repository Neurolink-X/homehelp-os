-- Enterprise control centre, private operational records; all writes and reads through guarded RPC.
create table homehelp_private.crm_notes(id uuid primary key default gen_random_uuid(), customer_id uuid not null references auth.users(id), author uuid not null references auth.users(id), note text not null check(length(trim(note)) between 1 and 1000), created_at timestamptz not null default now());
create table homehelp_private.incidents(id uuid primary key default gen_random_uuid(), booking_id uuid references public.bookings(id), title text not null check(length(trim(title)) between 1 and 120), description text not null check(length(trim(description)) between 1 and 2000), severity text not null check(severity in ('low','medium','high','critical')), status text not null default 'open' check(status in ('open','investigating','resolved')), resolution text, actor uuid not null references auth.users(id), created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table homehelp_private.expenses(id uuid primary key default gen_random_uuid(), category text not null check(category in ('operations','training','marketing','equipment','transport','other')), amount_paise bigint not null check(amount_paise between 1 and 1000000000), description text not null check(length(trim(description)) between 1 and 500), expense_date date not null, actor uuid not null references auth.users(id), created_at timestamptz not null default now());
create table homehelp_private.attendance(id uuid primary key default gen_random_uuid(), worker_id uuid not null references auth.users(id), work_date date not null, status text not null check(status in ('present','absent','leave')), note text check(length(note)<=500), actor uuid not null references auth.users(id), unique(worker_id,work_date));
create table homehelp_private.notifications(id uuid primary key default gen_random_uuid(), audience text not null check(audience in ('customer','professional','all')), title text not null check(length(trim(title)) between 1 and 120), body text not null check(length(trim(body)) between 1 and 1000), published boolean not null default false, actor uuid not null references auth.users(id), created_at timestamptz not null default now());
create table homehelp_private.campaigns(id uuid primary key default gen_random_uuid(), code text unique not null check(code ~ '^[A-Z0-9_-]{3,24}$'), kind text not null check(kind in ('coupon','referral')), amount_paise int not null check(amount_paise between 1 and 100000), starts_at timestamptz not null, ends_at timestamptz not null, check(ends_at>starts_at), enabled boolean not null default false, actor uuid not null references auth.users(id));
create table homehelp_private.client_errors(id bigint generated always as identity primary key, actor uuid not null references auth.users(id), route text not null check(route in ('home','services','book','cart','account','worker','admin','super-admin','other')), kind text not null check(kind in ('network','api','runtime')), http_status int check(http_status between 0 and 599), created_at timestamptz not null default now());
create index crm_customer_idx on homehelp_private.crm_notes(customer_id,created_at desc);
create index incidents_status_idx on homehelp_private.incidents(status,created_at desc);
create index error_actor_idx on homehelp_private.client_errors(actor,created_at desc);
create index expenses_date_idx on homehelp_private.expenses(expense_date);
create table public.peak_prices(zone_id uuid not null references public.zones(id),service_slug text not null references public.services(slug),start_hour int not null check(start_hour between 0 and 23),end_hour int not null check(end_hour between 1 and 24),check(end_hour>start_hour),multiplier_bps int not null check(multiplier_bps between 10000 and 15000),enabled boolean not null default false,primary key(zone_id,service_slug));
alter table public.peak_prices enable row level security;
revoke all on public.peak_prices from anon,authenticated;
grant select on public.peak_prices to anon,authenticated;
create policy public_peak_read on public.peak_prices for select to anon,authenticated using(enabled and exists(select 1 from public.zones z where z.id=zone_id and z.enabled) and exists(select 1 from public.services s where s.slug=service_slug and s.active));
create policy admin_peak_read on public.peak_prices for select to authenticated using((select homehelp_private.current_role())='super_admin');
alter table public.services add column image_slug text check(image_slug in ('hourly-help','bathroom','fridge','pack-unpack','utensils','kitchen-prep','dust-wipe','sweep-mop','pre-party','wardrobe','after-party','iron-fold','window','laundry','kitchen-cleaning','balcony','fan','cabinet','plant-care','car-surface'));
alter table public.services add column image_path text check(image_path ~ '^[0-9a-f-]{36}[.]webp$');
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('service-images','service-images',true,262144,array['image/webp']);
create policy homehelp_service_photo_upload on storage.objects for insert to authenticated with check(bucket_id='service-images' and (select homehelp_private.current_role())='super_admin' and name ~ '^[0-9a-f-]{36}[.]webp$');
-- Private tables inaccessible to client roles, including future default grants.
do $$declare n text;begin foreach n in array array['crm_notes','incidents','expenses','attendance','notifications','campaigns','client_errors'] loop execute format('alter table homehelp_private.%I enable row level security',n);execute format('revoke all on homehelp_private.%I from public,anon,authenticated',n);end loop;end;$$;
alter table public.bookings add column coupon_code text check(coupon_code ~ '^[A-Z0-9_-]{3,24}$');
grant insert(coupon_code) on public.bookings to authenticated;
create unique index coupon_once_per_customer on public.bookings(customer_id,coupon_code) where coupon_code is not null and status not in ('cancelled','expired');
create unique index one_enabled_referral_campaign on homehelp_private.campaigns(kind) where kind='referral' and enabled;
create table homehelp_private.referral_codes(user_id uuid primary key references auth.users(id),code text unique not null default upper(replace(gen_random_uuid()::text,'-','')));
create table homehelp_private.referral_attributions(invitee uuid primary key references auth.users(id),inviter uuid not null references auth.users(id),campaign_id uuid not null references homehelp_private.campaigns(id),reward_paise int not null check(reward_paise>0),created_at timestamptz not null default now(),qualified_booking uuid unique references public.bookings(id),qualified_at timestamptz,check(invitee<>inviter));
alter table homehelp_private.referral_codes enable row level security;
alter table homehelp_private.referral_attributions enable row level security;
revoke all on homehelp_private.referral_codes,homehelp_private.referral_attributions from public,anon,authenticated;
create function homehelp_private.coupon_value(p_code text) returns int language plpgsql security definer set search_path='' as $$
declare v int; code_norm text:=upper(trim(p_code));begin
 if auth.uid() is null then raise exception 'Sign in to apply a coupon';end if;
 select amount_paise into v from homehelp_private.campaigns where code=code_norm and kind='coupon' and enabled and now()>=starts_at and now()<ends_at for share;
 if v is null then raise exception 'Coupon is unavailable or expired';end if;
 if exists(select 1 from public.bookings where customer_id=auth.uid() and coupon_code=code_norm and status not in ('cancelled','expired')) then raise exception 'Coupon already used';end if;
 return v;
end;$$;
revoke all on function homehelp_private.coupon_value(text) from public,anon,authenticated;
grant execute on function homehelp_private.coupon_value(text) to authenticated;
create function homehelp_private.qualify_referral() returns trigger language plpgsql security definer set search_path='' as $$begin
 if new.status='completed' and old.status is distinct from new.status then
 update homehelp_private.referral_attributions set qualified_booking=new.id,qualified_at=now() where invitee=new.customer_id and qualified_booking is null;
 end if;return new;
end;$$;
revoke all on function homehelp_private.qualify_referral() from public,anon,authenticated;
create trigger qualify_referral after update on public.bookings for each row execute function homehelp_private.qualify_referral();


create table homehelp_private.employee_permissions(user_id uuid primary key references auth.users(id), scopes text[] not null check(scopes <@ array['crm','incidents','analytics','finance_read']::text[]), updated_by uuid not null references auth.users(id),updated_at timestamptz not null default now());
alter table homehelp_private.employee_permissions enable row level security;
revoke all on homehelp_private.employee_permissions from public,anon,authenticated;
create function homehelp_private.enterprise(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r text:=homehelp_private.current_role(); target uuid; v jsonb; q text:=left(coalesce(payload->>'search',''),100); offset_n int:=greatest(0,least(10000,coalesce((payload->>'offset')::int,0))); d date:=coalesce((payload->>'date')::date,(now() at time zone 'Asia/Kolkata')::date); v_slug text; state text; referrer uuid; camp homehelp_private.campaigns%rowtype; permitted text[]; required_scope text; 
begin
 if uid is null then raise exception 'Authentication required';end if;
 if action='report_error' then
  perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
  if (select count(*) from homehelp_private.client_errors where actor=uid and created_at>now()-interval '1 hour')<20 then insert into homehelp_private.client_errors(actor,route,kind,http_status) values(uid,payload->>'route',payload->>'kind',(payload->>'status')::int);end if;
  return '{"ok":true}'::jsonb;
 elsif action='coupon_quote' then
  return jsonb_build_object('discount_paise',homehelp_private.coupon_value(payload->>'code'));
 elsif action='referral_summary' then
  if r not in ('','customer') then raise exception 'Customer account required';end if;
  insert into homehelp_private.referral_codes(user_id) values(uid) on conflict(user_id) do nothing;
  return jsonb_build_object('code',(select code from homehelp_private.referral_codes where user_id=uid),'claimed',exists(select 1 from homehelp_private.referral_attributions where invitee=uid),'invited',(select count(*) from homehelp_private.referral_attributions where inviter=uid),'qualified',(select count(*) from homehelp_private.referral_attributions where inviter=uid and qualified_booking is not null),'reward_paise',(select coalesce(sum(reward_paise),0) from homehelp_private.referral_attributions where inviter=uid and qualified_booking is not null),'active',exists(select 1 from homehelp_private.campaigns where kind='referral' and enabled and now()>=starts_at and now()<ends_at));
 elsif action='claim_referral' then
  if r not in ('','customer') then raise exception 'Customer account required';end if;
  perform 1 from auth.users where id=uid for update;
  if exists(select 1 from public.bookings where customer_id=uid) or exists(select 1 from homehelp_private.referral_attributions where invitee=uid) then raise exception 'Referral only available before first booking';end if;
  select user_id into referrer from homehelp_private.referral_codes where code=upper(trim(payload->>'code'));
  if referrer is null or referrer=uid then raise exception 'Invalid referral code';end if;
  select * into camp from homehelp_private.campaigns where kind='referral' and enabled and now()>=starts_at and now()<ends_at for share;
  if not found then raise exception 'No active referral program';end if;
  insert into homehelp_private.referral_attributions(invitee,inviter,campaign_id,reward_paise) values(uid,referrer,camp.id,camp.amount_paise);
  return '{"ok":true}'::jsonb;
 elsif action='inbox' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,title,body,created_at from homehelp_private.notifications where published and audience in ('all',case when r='professional' then 'professional' else 'customer' end) order by created_at desc limit 30)x;return v;
 end if;
 if r='employee' then
 select scopes into permitted from homehelp_private.employee_permissions where user_id=uid;
 if action='my_permissions' then return to_jsonb(coalesce(permitted,array[]::text[]));end if;
 required_scope:=case when action in ('customers','notes','save_note') then 'crm' when action in ('incidents','create_incident','update_incident') then 'incidents' when action in ('analytics','forecast') then 'analytics' when action in ('finance','finance_report') then 'finance_read' else null end;
 if required_scope is null or not coalesce(required_scope=any(permitted),false) then raise exception 'Employee permission required';end if;
 elsif r not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action in ('finance','finance_report','expense','services','save_service','roles','set_role','set_employee','peak','set_peak','campaigns','save_campaign','errors','health','notifications','save_notification','publish_notification') and r<>'super_admin' and not (r='employee' and action in ('finance','finance_report') and required_scope='finance_read') then raise exception 'Super admin permission required';end if;
 target:=nullif(payload->>'id','')::uuid;
 case action
 when 'overview' then
 return jsonb_build_object('requested',(select count(*) from public.bookings where status='requested'),'active',(select count(*) from public.bookings where status in ('assigned','en_route','in_progress')),'completed',(select count(*) from public.bookings where status='completed'),'pending_workers',(select count(*) from public.worker_applications where status='pending'),'open_tickets',(select count(*) from public.support_tickets where status='open'),'open_incidents',(select count(*) from homehelp_private.incidents where status<>'resolved'),'approved_workers',(select count(*) from public.worker_applications where status='approved'),'enabled_zones',(select count(*) from public.zones where enabled));
 when 'bookings' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select b.id,b.service_slug,b.status,b.starts_at,b.total_paise,b.mode,z.city,z.pincode,b.worker_id from public.bookings b join public.zones z on z.id=b.zone_id where (coalesce(payload->>'status','')='' or b.status=payload->>'status') and (q='' or b.id::text ilike '%'||q||'%' or b.service_slug ilike '%'||q||'%' or z.pincode=q or z.city ilike '%'||q||'%') order by b.created_at desc,b.id limit 30 offset offset_n)x;return v;
 when 'customers' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select u.id,u.email,u.created_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u where coalesce(u.raw_app_meta_data->>'role','') in ('','customer') and (q='' or u.email ilike '%'||q||'%' or u.id::text=q) order by u.created_at desc,u.id limit 30 offset offset_n)x;return v;
 when 'notes' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,note,created_at from homehelp_private.crm_notes where customer_id=target order by created_at desc limit 50)x;return v;
 when 'save_note' then
 if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','') in ('','customer')) then raise exception 'Customer not found';end if;
 insert into homehelp_private.crm_notes(customer_id,author,note) values(target,uid,trim(payload->>'note'));
 when 'incidents' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,booking_id,title,description,severity,status,resolution,created_at from homehelp_private.incidents order by created_at desc limit 30 offset offset_n)x;return v;
 when 'create_incident' then
 insert into homehelp_private.incidents(booking_id,title,description,severity,actor) values(nullif(payload->>'booking_id','')::uuid,trim(payload->>'title'),trim(payload->>'description'),payload->>'severity',uid) returning id into target;
 when 'update_incident' then
 state:=payload->>'status';if state not in ('investigating','resolved') or (state='resolved' and coalesce(length(trim(payload->>'resolution')),0)<3) then raise exception 'Resolution required';end if;
 update homehelp_private.incidents set status=state,resolution=left(payload->>'resolution',2000),updated_at=now() where id=target and status<>'resolved';if not found then raise exception 'Open incident not found';end if;
 when 'attendance' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select w.user_id,w.full_name,w.city,a.status,a.note,(select count(*) from public.professional_slots s where s.worker_id=w.user_id and (s.available_from at time zone 'Asia/Kolkata')::date<=d and (s.available_until at time zone 'Asia/Kolkata')::date>=d) as slots from public.worker_applications w left join homehelp_private.attendance a on a.worker_id=w.user_id and a.work_date=d where w.status='approved' order by w.full_name,w.user_id limit 30 offset offset_n)x;return v;
 when 'worker_slots' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select s.id,s.worker_id,s.zone_id,s.available_from,s.available_until,z.city,z.pincode from public.professional_slots s join public.zones z on z.id=s.zone_id where s.worker_id=target and s.available_until>=now() order by s.available_from limit 100)x;return v;
 when 'schedule_worker' then
 if not exists(select 1 from public.worker_applications w where w.user_id=target and w.status='approved' and w.kyc_verified and w.training_verified for update) then raise exception 'Approved professional required';end if;
 if not exists(select 1 from public.zones z where z.id=(payload->>'zone_id')::uuid and z.enabled) or (payload->>'from')::timestamptz<now() or (payload->>'from')::timestamptz>now()+interval '30 days' or (payload->>'until')::timestamptz<=(payload->>'from')::timestamptz or (payload->>'until')::timestamptz>(payload->>'from')::timestamptz+interval '12 hours' then raise exception 'Invalid shift';end if;
 insert into public.professional_slots(worker_id,zone_id,available_from,available_until) values(target,(payload->>'zone_id')::uuid,(payload->>'from')::timestamptz,(payload->>'until')::timestamptz);
 when 'remove_worker_slot' then
 if not exists(select 1 from public.professional_slots s join public.worker_applications w on w.user_id=s.worker_id where s.id=target for update of w) then raise exception 'Shift not found';end if;
 if exists(select 1 from public.professional_slots s join public.bookings b on b.worker_id=s.worker_id and b.zone_id=s.zone_id where s.id=target and b.status in ('assigned','en_route','in_progress') and b.starts_at<s.available_until and b.starts_at+make_interval(mins=>b.minutes)>s.available_from) then raise exception 'Shift has an assigned visit';end if;
 delete from public.professional_slots where id=target;
 when 'mark_attendance' then
 if not exists(select 1 from public.worker_applications w where w.user_id=target and status='approved') or d>(now() at time zone 'Asia/Kolkata')::date then raise exception 'Invalid attendance record';end if;
 insert into homehelp_private.attendance(worker_id,work_date,status,note,actor) values(target,d,payload->>'status',left(payload->>'note',500),uid) on conflict(worker_id,work_date) do update set status=excluded.status,note=excluded.note,actor=excluded.actor;
 when 'finance_report' then
 if (payload->>'from')::date is null or (payload->>'to')::date is null or (payload->>'from')::date>(payload->>'to')::date or (payload->>'to')::date-(payload->>'from')::date>365 or (payload->>'to')::date>d then raise exception 'Choose a valid date range up to 366 days';end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.report_date),'[]'::jsonb) into v from (
 with days as (select g::date as report_date from generate_series((payload->>'from')::date,(payload->>'to')::date,interval '1 day') g),
 completed as (select b.id,b.total_paise,(min(ev.created_at) at time zone 'Asia/Kolkata')::date as report_date from public.bookings b join public.booking_events ev on ev.booking_id=b.id and ev.event='completed' where b.status='completed' and ev.created_at>=((payload->>'from')::date::timestamp at time zone 'Asia/Kolkata') and ev.created_at<(((payload->>'to')::date+1)::timestamp at time zone 'Asia/Kolkata') group by b.id,b.total_paise),
 revenue as (select report_date,count(*) as visits,sum(total_paise) as gross from completed group by report_date),
 wages as (select (created_at at time zone 'Asia/Kolkata')::date as report_date,sum(earning_paise) as earnings from public.professional_earnings where created_at>=((payload->>'from')::date::timestamp at time zone 'Asia/Kolkata') and created_at<(((payload->>'to')::date+1)::timestamp at time zone 'Asia/Kolkata') group by 1),
 costs as (select expense_date as report_date,sum(amount_paise) as expenses from homehelp_private.expenses where expense_date between (payload->>'from')::date and (payload->>'to')::date group by 1),
 rewards as (select (qualified_at at time zone 'Asia/Kolkata')::date as report_date,sum(reward_paise) as referral_rewards from homehelp_private.referral_attributions where qualified_at>=((payload->>'from')::date::timestamp at time zone 'Asia/Kolkata') and qualified_at<(((payload->>'to')::date+1)::timestamp at time zone 'Asia/Kolkata') group by 1)
 select days.report_date,coalesce(revenue.visits,0) as visits,coalesce(revenue.gross,0) as gross,coalesce(wages.earnings,0) as earnings,coalesce(costs.expenses,0) as expenses,coalesce(rewards.referral_rewards,0) as referral_rewards,coalesce(revenue.gross,0)-coalesce(wages.earnings,0)-coalesce(costs.expenses,0)-coalesce(rewards.referral_rewards,0) as contribution from days left join revenue using(report_date) left join wages using(report_date) left join costs using(report_date) left join rewards using(report_date)
 )x;return v;
 when 'finance' then
 return jsonb_build_object('gross',(select coalesce(sum(b.total_paise),0) from public.bookings b where b.status='completed' and exists(select 1 from public.booking_events ev where ev.booking_id=b.id and ev.event='completed' and ev.created_at>=now()-interval '30 days')),'earnings',(select coalesce(sum(earning_paise),0) from public.professional_earnings where created_at>=now()-interval '30 days'),'referral_rewards',(select coalesce(sum(reward_paise),0) from homehelp_private.referral_attributions where qualified_at>=now()-interval '30 days'),'expenses',(select coalesce(sum(amount_paise),0) from homehelp_private.expenses where expense_date>=d-29 and expense_date<=d),'records',(select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from (select id,category,amount_paise,description,expense_date from homehelp_private.expenses order by expense_date desc,created_at desc limit 30)x));
 when 'expense' then
 if d>current_date then raise exception 'Expense date cannot be in future';end if;
 insert into homehelp_private.expenses(category,amount_paise,description,expense_date,actor) values(payload->>'category',(payload->>'amount_paise')::bigint,trim(payload->>'description'),d,uid) returning id into target;
 when 'services' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select slug,name,category,description,active,image_slug,image_path from public.services order by active desc,name)x;return v;
 when 'save_service' then
 v_slug:=payload->>'slug';
 if coalesce(length(trim(payload->>'name')),0) not between 2 and 80 or length(coalesce(payload->>'description',''))>1000 or (payload ? 'category' and payload->>'category' not in ('Home care','Cleaning','Kitchen','Laundry','Other')) then raise exception 'Invalid service text';end if;
 if nullif(payload->>'image_path','') is not null and not exists(select 1 from storage.objects o where o.bucket_id='service-images' and o.name=payload->>'image_path') then raise exception 'Uploaded image not found';end if;
 if v_slug ~ '^custom-[a-z0-9]+(-[a-z0-9]+)*$' and length(v_slug)<=64 then
  if (payload->>'active')::boolean and (length(trim(coalesce(payload->>'description','')))<10 or (nullif(payload->>'image_path','') is null and nullif(payload->>'image_slug','') is null)) then raise exception 'Published service needs description and photo';end if;
  insert into public.services(slug,name,category,description,active,image_slug,image_path) values(v_slug,trim(payload->>'name'),payload->>'category',coalesce(payload->>'description',''),(payload->>'active')::boolean,nullif(payload->>'image_slug',''),nullif(payload->>'image_path','')) on conflict(slug) do update set name=excluded.name,category=excluded.category,description=excluded.description,active=excluded.active,image_slug=excluded.image_slug,image_path=excluded.image_path;
 else
  update public.services set name=trim(payload->>'name'),category=coalesce(payload->>'category',category),description=coalesce(payload->>'description',''),active=(payload->>'active')::boolean,image_slug=nullif(payload->>'image_slug',''),image_path=nullif(payload->>'image_path','') where services.slug=v_slug and services.slug in ('hourly-help','bathroom','fridge','pack-unpack','utensils','kitchen-prep','dust-wipe','sweep-mop','pre-party','wardrobe','after-party','iron-fold','window','laundry','kitchen-cleaning','balcony','fan','cabinet','plant-care','car-surface');if not found then raise exception 'Supported service not found';end if;
 end if;
 when 'roles' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select u.id,u.email,coalesce(u.raw_app_meta_data->>'role','customer') as role,coalesce(ep.scopes,array[]::text[]) as scopes from auth.users u left join homehelp_private.employee_permissions ep on ep.user_id=u.id where q='' or u.email ilike '%'||q||'%' order by u.created_at desc,u.id limit 30 offset offset_n)x;return v;
 when 'set_employee' then
 if target=uid or target is null or jsonb_typeof(payload->'scopes') is distinct from 'array' then raise exception 'Invalid employee permissions';end if;
 select array(select distinct jsonb_array_elements_text(payload->'scopes')) into permitted;
 if cardinality(permitted)=0 or not permitted <@ array['crm','incidents','analytics','finance_read']::text[] or array_position(permitted,null) is not null then raise exception 'Select supported scopes';end if;
 update auth.users set raw_app_meta_data=coalesce(raw_app_meta_data,'{}'::jsonb)||jsonb_build_object('role','employee') where id=target and email_confirmed_at is not null and coalesce(raw_app_meta_data->>'role','customer') in ('customer','employee');if not found then raise exception 'Verified customer or employee required';end if;
 insert into homehelp_private.employee_permissions(user_id,scopes,updated_by) values(target,permitted,uid) on conflict(user_id) do update set scopes=excluded.scopes,updated_by=excluded.updated_by,updated_at=now();
 when 'set_role' then
 state:=payload->>'role';if state not in ('admin','customer') or target=uid then raise exception 'Role change prohibited';end if;
 update auth.users set raw_app_meta_data=coalesce(raw_app_meta_data,'{}'::jsonb)||jsonb_build_object('role',state) where id=target and email_confirmed_at is not null and coalesce(raw_app_meta_data->>'role','customer') in ('customer','admin','employee') and (state='customer' or coalesce(raw_app_meta_data->>'role','customer')<>'employee');if not found then raise exception 'Verified account required; revoke employee first';end if;delete from homehelp_private.employee_permissions where user_id=target;
 when 'peak' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select p.*,z.city,z.pincode from public.peak_prices p join public.zones z on z.id=p.zone_id order by z.city,p.service_slug limit 100)x;return v;
 when 'set_peak' then
 insert into public.peak_prices(zone_id,service_slug,start_hour,end_hour,multiplier_bps,enabled) values((payload->>'zone_id')::uuid,payload->>'service_slug',(payload->>'start_hour')::int,(payload->>'end_hour')::int,(payload->>'multiplier_bps')::int,(payload->>'enabled')::boolean) on conflict(zone_id,service_slug) do update set start_hour=excluded.start_hour,end_hour=excluded.end_hour,multiplier_bps=excluded.multiplier_bps,enabled=excluded.enabled;
 when 'notifications' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,audience,title,body,published,created_at from homehelp_private.notifications order by created_at desc limit 30 offset offset_n)x;return v;
 when 'save_notification' then
 insert into homehelp_private.notifications(audience,title,body,actor) values(payload->>'audience',trim(payload->>'title'),trim(payload->>'body'),uid) returning id into target;
 when 'publish_notification' then
 update homehelp_private.notifications set published=(payload->>'published')::boolean where id=target;if not found then raise exception 'Notice not found';end if;
 when 'campaigns' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select c.id,c.code,c.kind,c.amount_paise,c.starts_at,c.ends_at,c.enabled,case when c.kind='coupon' then (select count(*) from public.bookings b where b.coupon_code=c.code and b.status not in ('cancelled','expired')) else (select count(*) from homehelp_private.referral_attributions a where a.campaign_id=c.id) end as usage_count from homehelp_private.campaigns c order by c.starts_at desc limit 30 offset offset_n)x;return v;
 when 'save_campaign' then
 insert into homehelp_private.campaigns(code,kind,amount_paise,starts_at,ends_at,enabled,actor) values(upper(trim(payload->>'code')),payload->>'kind',(payload->>'amount_paise')::int,(payload->>'starts_at')::timestamptz,(payload->>'ends_at')::timestamptz,coalesce((payload->>'enabled')::boolean,false),uid) on conflict(code) do update set amount_paise=excluded.amount_paise,starts_at=excluded.starts_at,ends_at=excluded.ends_at,enabled=excluded.enabled where campaigns.kind=excluded.kind;if not found then raise exception 'Existing campaign type cannot change';end if;
 when 'health' then
 return jsonb_build_object('checked_at',now(),'database','reachable','dispatch_job',(select jsonb_build_object('active',j.active,'schedule',j.schedule,'last_status',r.status,'last_run',r.start_time,'last_finished',r.end_time) from cron.job j left join lateral(select status,start_time,end_time from cron.job_run_details where jobid=j.jobid order by start_time desc limit 1)r on true where j.jobname='homehelp-booking-operations'),'failed_runs_24h',(select count(*) from cron.job_run_details r join cron.job j on j.jobid=r.jobid where j.jobname='homehelp-booking-operations' and r.start_time>=now()-interval '24 hours' and r.status='failed'),'old_requests',(select count(*) from public.bookings where status='requested' and starts_at<now()-interval '15 minutes'),'client_errors_24h',(select count(*) from homehelp_private.client_errors where created_at>=now()-interval '24 hours'));
 when 'errors' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select route,kind,http_status,created_at from homehelp_private.client_errors order by created_at desc limit 100)x;return v;
 when 'forecast' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select day::date as day, count(b.id) as samples, round(count(b.id)::numeric/8,1) as expected_requests from generate_series((now() at time zone 'Asia/Kolkata')::date+1,(now() at time zone 'Asia/Kolkata')::date+7,interval '1 day') day left join public.bookings b on b.created_at>=((now() at time zone 'Asia/Kolkata')::date-56)::timestamp at time zone 'Asia/Kolkata' and b.created_at<((now() at time zone 'Asia/Kolkata')::date)::timestamp at time zone 'Asia/Kolkata' and extract(isodow from b.created_at at time zone 'Asia/Kolkata')=extract(isodow from day) group by day order by day)x;return v;
 when 'analytics' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select day::date, (select count(*) from public.bookings b where (b.created_at at time zone 'Asia/Kolkata')::date=day::date) as requests,(select count(*) from public.bookings b where b.status='completed' and (b.starts_at at time zone 'Asia/Kolkata')::date=day::date) as completed from generate_series((now() at time zone 'Asia/Kolkata')::date-27,(now() at time zone 'Asia/Kolkata')::date,interval '1 day') day)x;return v;
 else raise exception 'Unknown enterprise operation';
 end case;
 insert into public.operations_audit(actor,action,target) values(uid,'enterprise_'||action,target);
 return jsonb_build_object('ok',true,'id',target);
end;$$;
revoke all on function homehelp_private.enterprise(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.enterprise(text,jsonb) to authenticated;
create function public.homehelp_enterprise(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.enterprise(action,payload)$$;
revoke all on function public.homehelp_enterprise(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_enterprise(text,jsonb) to authenticated;

create or replace function public.price_booking() returns trigger language plpgsql security invoker set search_path='' as $$
declare rate integer; peak integer; local_hour integer;
begin
 if cardinality(new.task_slugs)>20 or cardinality(new.task_slugs)<>(select count(distinct x) from unnest(new.task_slugs) x) then raise exception 'Invalid task selection'; end if;
 if exists(select 1 from unnest(new.task_slugs) x where x in ('hourly-help','wardrobe','cabinet','plant-care','car-surface') or x like 'custom-%' or not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Select specialised tasks separately'; end if;
 if cardinality(new.task_slugs)>0 and new.service_slug<>'hourly-help' then raise exception 'Multiple tasks require hourly help'; end if;
 if not exists(select 1 from public.zones where id=new.zone_id and enabled) then raise exception 'Area not serviceable'; end if;
 if not exists(select 1 from public.services where slug=new.service_slug and active) then raise exception 'Service unavailable'; end if;
 select price_paise into rate from public.service_prices where zone_id=new.zone_id and service_slug=new.service_slug and minutes=new.minutes and enabled;
 if rate is null then raise exception 'Price not configured for this locality and duration'; end if;
 local_hour:=extract(hour from new.starts_at at time zone 'Asia/Kolkata')::int;
 select multiplier_bps into peak from public.peak_prices where zone_id=new.zone_id and service_slug=new.service_slug and enabled and local_hour>=start_hour and local_hour<end_hour;
 rate:=ceil(rate::numeric*coalesce(peak,10000)/10000);
 if new.coupon_code is not null then if new.mode='recurring' or new.series_id is not null then raise exception 'Coupons are only available for one-time visits';end if;new.coupon_code:=upper(trim(new.coupon_code));rate:=greatest(1,rate-homehelp_private.coupon_value(new.coupon_code));end if;
 if new.expected_price_paise is distinct from rate then raise exception 'Price changed; review your updated quote'; end if;
 if new.starts_at < now()-interval '5 minutes' then raise exception 'Choose a future booking time'; end if;
 new.total_paise:=rate; return new;
end; $$;

revoke execute on function public.price_booking() from public,anon,authenticated;

create or replace function homehelp_private.repeat_visits() returns integer language plpgsql security invoker set search_path='' as $$
declare b public.bookings%rowtype; next_time timestamptz; n int:=0; inserted int; begin
 for b in select * from public.bookings where mode='recurring' and series_id is null and repeat_enabled and status='completed' and recurrence is not null and (repeat_paused_until is null or repeat_paused_until<=now()) order by id limit 100 for update skip locked loop
 if not exists(select 1 from public.zones where id=b.zone_id and enabled) or not exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug where p.zone_id=b.zone_id and p.service_slug=b.service_slug and p.minutes=b.minutes and p.enabled and s.active and true) then continue; end if;
 select greatest(b.starts_at,coalesce(b.repeat_cursor,b.starts_at),coalesce(max(starts_at),b.starts_at)) into next_time from public.bookings where series_id=b.id;
 next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end;
 while next_time<now()+interval '15 minutes' loop next_time:=next_time+case when b.recurrence='daily' then interval '1 day' else interval '7 days' end; end loop;
 if next_time<=now()+interval '24 hours' and exists(select 1 from public.service_prices p left join public.peak_prices k on k.zone_id=p.zone_id and k.service_slug=p.service_slug and k.enabled and extract(hour from next_time at time zone 'Asia/Kolkata')>=k.start_hour and extract(hour from next_time at time zone 'Asia/Kolkata')<k.end_hour where p.zone_id=b.zone_id and p.service_slug=b.service_slug and p.minutes=b.minutes and p.enabled and ceil(p.price_paise::numeric*coalesce(k.multiplier_bps,10000)/10000)=b.total_paise) then
 begin
 insert into public.bookings(customer_id,service_slug,zone_id,mode,starts_at,minutes,address,recurrence,request_key,task_slugs,series_id,repeat_enabled,expected_price_paise) values(b.customer_id,b.service_slug,b.zone_id,'scheduled',next_time,b.minutes,b.address,null,gen_random_uuid(),b.task_slugs,b.id,false,b.total_paise) on conflict do nothing;
 get diagnostics inserted=row_count; n:=n+inserted;
 exception when others then raise warning 'Repeat generation skipped for %',b.id;
 end; end if;
 end loop; return n;
end; $$;
revoke all on function homehelp_private.repeat_visits() from public,anon,authenticated;

-- Prevent overlapping worker shifts across localities; shared by existing and admin scheduling.
create function homehelp_private.validate_shift() returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform 1 from public.worker_applications where user_id=new.worker_id for update;
 if exists(select 1 from public.professional_slots s where s.worker_id=new.worker_id and s.id<>new.id and tstzrange(s.available_from,s.available_until,'[)') && tstzrange(new.available_from,new.available_until,'[)')) then raise exception 'Professional already has an overlapping shift';end if;
 return new;
end;$$;
revoke all on function homehelp_private.validate_shift() from public,anon,authenticated;
create trigger validate_shift before insert or update on public.professional_slots for each row execute function homehelp_private.validate_shift();

CREATE OR REPLACE FUNCTION homehelp_private.dispatch()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare b public.bookings%rowtype; candidate uuid; n int:=0; begin
 for b in select * from public.bookings where status='requested' and starts_at between now()-interval '30 minutes' and now()+interval '24 hours' order by starts_at,id limit 100 for update skip locked loop
 candidate:=null;
 select w.user_id into candidate from public.worker_applications w
 where w.status='approved' and w.kyc_verified and w.training_verified and exists(select 1 from public.professional_pay_rules pay where pay.zone_id=b.zone_id and pay.service_slug=b.service_slug and pay.enabled) and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(b.starts_at,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')) and w.verified_skills @> (case when b.service_slug='hourly-help' then array['hourly-help']::text[]||b.task_slugs else array[b.service_slug] end) and exists(select 1 from public.professional_slots s where s.worker_id=w.user_id and s.zone_id=b.zone_id and s.available_from<=greatest(b.starts_at,now()) and s.available_until>=greatest(b.starts_at,now())+make_interval(mins=>b.minutes))
 and exists(select 1 from public.zones z where z.id=b.zone_id and z.enabled) and not exists(select 1 from public.bookings other where other.worker_id=w.user_id and other.status in ('assigned','en_route','in_progress') and (other.status in ('en_route','in_progress') or (tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)'))))
 order by (select count(*) from public.bookings j where j.worker_id=w.user_id and j.status='completed' and j.starts_at>=now()-interval '7 days'),w.created_at,w.user_id limit 1 for update of w skip locked;
 if candidate is not null then
 if not exists(select 1 from public.bookings other where other.worker_id=candidate and other.status in ('assigned','en_route','in_progress') and tstzrange(other.starts_at,other.starts_at+make_interval(mins=>other.minutes),'[)') && tstzrange(greatest(b.starts_at,now()),greatest(b.starts_at,now())+make_interval(mins=>b.minutes),'[)')) then
 update public.bookings set worker_id=candidate,status='assigned',starts_at=greatest(b.starts_at,now()) where id=b.id; n:=n+1;
 end if; end if;
 end loop; return n;
end; $function$
;
