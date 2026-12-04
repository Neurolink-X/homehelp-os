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
-- Private tables inaccessible to client roles, including future default grants.
do $$declare n text;begin foreach n in array array['crm_notes','incidents','expenses','attendance','notifications','campaigns','client_errors'] loop execute format('alter table homehelp_private.%I enable row level security',n);execute format('revoke all on homehelp_private.%I from public,anon,authenticated',n);end loop;end;$$;
create function homehelp_private.enterprise(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r text:=homehelp_private.current_role(); target uuid; v jsonb; q text:=left(coalesce(payload->>'search',''),100); offset_n int:=greatest(0,least(10000,coalesce((payload->>'offset')::int,0))); d date:=coalesce((payload->>'date')::date,(now() at time zone 'Asia/Kolkata')::date); v_slug text; state text; 
begin
 if uid is null then raise exception 'Authentication required';end if;
 if action='report_error' then
  perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
  if (select count(*) from homehelp_private.client_errors where actor=uid and created_at>now()-interval '1 hour')<20 then insert into homehelp_private.client_errors(actor,route,kind,http_status) values(uid,payload->>'route',payload->>'kind',(payload->>'status')::int);end if;
  return '{"ok":true}'::jsonb;
 elsif action='inbox' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,title,body,created_at from homehelp_private.notifications where published and audience in ('all',case when r='professional' then 'professional' else 'customer' end) order by created_at desc limit 30)x;return v;
 end if;
 if r not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action in ('finance','expense','services','save_service','roles','set_role','peak','set_peak','campaigns','save_campaign','errors','notifications','save_notification','publish_notification') and r<>'super_admin' then raise exception 'Super admin permission required';end if;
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
 when 'mark_attendance' then
 if not exists(select 1 from public.worker_applications w where w.user_id=target and status='approved') or d>(now() at time zone 'Asia/Kolkata')::date then raise exception 'Invalid attendance record';end if;
 insert into homehelp_private.attendance(worker_id,work_date,status,note,actor) values(target,d,payload->>'status',left(payload->>'note',500),uid) on conflict(worker_id,work_date) do update set status=excluded.status,note=excluded.note,actor=excluded.actor;
 when 'finance' then
 return jsonb_build_object('gross',(select coalesce(sum(total_paise),0) from public.bookings where status='completed' and starts_at>=now()-interval '30 days'),'earnings',(select coalesce(sum(earning_paise),0) from public.professional_earnings where created_at>=now()-interval '30 days'),'expenses',(select coalesce(sum(amount_paise),0) from homehelp_private.expenses where expense_date>=current_date-29),'records',(select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) from (select category,amount_paise,description,expense_date from homehelp_private.expenses order by expense_date desc,created_at desc limit 30)x));
 when 'expense' then
 if d>current_date then raise exception 'Expense date cannot be in future';end if;
 insert into homehelp_private.expenses(category,amount_paise,description,expense_date,actor) values(payload->>'category',(payload->>'amount_paise')::bigint,trim(payload->>'description'),d,uid) returning id into target;
 when 'services' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select slug,name,category,description,active,image_slug from public.services order by active desc,name)x;return v;
 when 'save_service' then
 v_slug:=payload->>'slug';if length(trim(payload->>'name')) not between 2 and 80 or length(coalesce(payload->>'description',''))>1000 then raise exception 'Invalid service text';end if;
 update public.services set name=trim(payload->>'name'),description=coalesce(payload->>'description',''),active=(payload->>'active')::boolean,image_slug=nullif(payload->>'image_slug','') where services.slug=v_slug and services.slug in ('hourly-help','bathroom','fridge','pack-unpack','utensils','kitchen-prep','dust-wipe','sweep-mop','pre-party','wardrobe','after-party','iron-fold','window','laundry','kitchen-cleaning','balcony','fan','cabinet','plant-care','car-surface');if not found then raise exception 'Supported service not found';end if;
 when 'roles' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,email,coalesce(raw_app_meta_data->>'role','customer') as role from auth.users where q='' or email ilike '%'||q||'%' order by created_at desc,id limit 30 offset offset_n)x;return v;
 when 'set_role' then
 state:=payload->>'role';if state not in ('admin','customer') or target=uid then raise exception 'Role change prohibited';end if;
 update auth.users set raw_app_meta_data=coalesce(raw_app_meta_data,'{}'::jsonb)||jsonb_build_object('role',state) where id=target and email_confirmed_at is not null and coalesce(raw_app_meta_data->>'role','customer') in ('customer','admin');if not found then raise exception 'Verified customer or admin required';end if;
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
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select id,code,kind,amount_paise,starts_at,ends_at,enabled from homehelp_private.campaigns order by starts_at desc limit 30 offset offset_n)x;return v;
 when 'save_campaign' then
 -- Draft-only until booking redemption and referral attribution are implemented.
 insert into homehelp_private.campaigns(code,kind,amount_paise,starts_at,ends_at,enabled,actor) values(upper(trim(payload->>'code')),payload->>'kind',(payload->>'amount_paise')::int,(payload->>'starts_at')::timestamptz,(payload->>'ends_at')::timestamptz,false,uid) on conflict(code) do update set kind=excluded.kind,amount_paise=excluded.amount_paise,starts_at=excluded.starts_at,ends_at=excluded.ends_at,enabled=false;
 when 'errors' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v from (select route,kind,http_status,created_at from homehelp_private.client_errors order by created_at desc limit 100)x;return v;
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
 if exists(select 1 from unnest(new.task_slugs) x where x in ('hourly-help','wardrobe','cabinet','plant-care','car-surface') or not exists(select 1 from public.services s where s.slug=x and s.active)) then raise exception 'Select specialised tasks separately'; end if;
 if cardinality(new.task_slugs)>0 and new.service_slug<>'hourly-help' then raise exception 'Multiple tasks require hourly help'; end if;
 if not exists(select 1 from public.zones where id=new.zone_id and enabled) then raise exception 'Area not serviceable'; end if;
 if not exists(select 1 from public.services where slug=new.service_slug and active) then raise exception 'Service unavailable'; end if;
 select price_paise into rate from public.service_prices where zone_id=new.zone_id and service_slug=new.service_slug and minutes=new.minutes and enabled;
 if rate is null then raise exception 'Price not configured for this locality and duration'; end if;
 local_hour:=extract(hour from new.starts_at at time zone 'Asia/Kolkata')::int;
 select multiplier_bps into peak from public.peak_prices where zone_id=new.zone_id and service_slug=new.service_slug and enabled and local_hour>=start_hour and local_hour<end_hour;
 rate:=ceil(rate::numeric*coalesce(peak,10000)/10000);
 if new.expected_price_paise is distinct from rate then raise exception 'Price changed; review your updated quote'; end if;
 if new.starts_at < now()-interval '5 minutes' then raise exception 'Choose a future booking time'; end if;
 new.total_paise:=rate; return new;
end; $$;

revoke execute on function public.price_booking() from public,anon,authenticated;
