-- Prepare real supply before opening coverage. Never create fictitious professionals.
create or replace function homehelp_private.guard_base_city() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.worker_applications w join public.zones z on z.id=new.zone_id where w.user_id=new.worker_id and w.status='approved' and lower(trim(w.city))=lower(trim(z.city))) then raise exception 'Choose a work area in your registered city';end if;return new;
end;$$;
create function homehelp_private.launch_ready(z uuid) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug and s.active where p.zone_id=z and p.enabled and p.price_paise>0)
 and not exists(select 1 from public.service_prices p join public.services s on s.slug=p.service_slug and s.active where p.zone_id=z and p.enabled and (
  not exists(select 1 from public.professional_pay_rules pay where pay.zone_id=z and pay.service_slug=p.service_slug and pay.enabled and pay.share_bps>0)
  or not exists(select 1 from public.professional_slots sl join public.worker_applications w on w.user_id=sl.worker_id join homehelp_private.worker_base_zones base on base.worker_id=w.user_id join public.zones bz on bz.id=base.zone_id join public.zones dest on dest.id=z where sl.zone_id=z and w.status='approved' and w.kyc_verified and w.training_verified and w.training_passed_at is not null and w.verified_skills @> array[p.service_slug] and lower(trim(w.city))=lower(trim(dest.city)) and lower(trim(bz.city))=lower(trim(dest.city)) and (base.zone_id=z or (bz.enabled and exists(select 1 from homehelp_private.locality_distances d where d.zone_a=least(base.zone_id,z) and d.zone_b=greatest(base.zone_id,z) and d.metres<=least(5000,base.max_metres)))) and sl.available_from<now()+interval '7 days' and sl.available_until>=greatest(sl.available_from,now())+make_interval(mins=>p.minutes)
  and not exists(select 1 from homehelp_private.attendance a where a.worker_id=w.user_id and a.work_date=(greatest(sl.available_from,now()) at time zone 'Asia/Kolkata')::date and a.status in ('absent','leave')))
 ))
$$;
revoke all on function homehelp_private.launch_ready(uuid) from public,anon,authenticated;
create function homehelp_private.guard_zone_launch() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is not null and new.enabled and (tg_op='INSERT' or not old.enabled) then
  if tg_op='INSERT' then raise exception 'Create the PIN disabled, then configure staffing and tariffs';end if;
  if not homehelp_private.launch_ready(new.id) then raise exception 'Launch blocked: verified pricing, compensation, worker base and shift required';end if;
 end if;return new;
end;$$;
revoke all on function homehelp_private.guard_zone_launch() from public,anon,authenticated;
create trigger homehelp_zone_launch before insert or update of enabled on public.zones for each row execute function homehelp_private.guard_zone_launch();
create function homehelp_private.launch_desk(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text:=coalesce(homehelp_private.current_role(),''); z uuid; w uuid; result jsonb; q text:=lower(left(trim(coalesce(payload->>'query','')),100)); off int:=least(100000,greatest(0,coalesce((payload->>'offset')::int,0)));
begin
 if uid is null or ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action='inquiries' then
 select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select t.id,t.subject,t.message,t.status,t.created_at,u.email,coalesce(p.full_name,u.raw_user_meta_data->>'full_name') as full_name,coalesce(p.phone,nullif(u.phone,'')) as phone from public.support_tickets t join auth.users u on u.id=t.user_id left join homehelp_private.contact_profiles p on p.user_id=t.user_id where t.subject like 'Assisted visit — %' and (q='' or position(q in lower(concat_ws(' ',t.subject,t.message,u.email,p.full_name,p.phone,t.id::text)))>0) order by t.created_at desc,t.id limit 25 offset off)x;return result;
 end if;
 if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
 if action='prelaunch_base' then
 z:=(payload->>'zone_id')::uuid;w:=(payload->>'worker_id')::uuid;
 if not exists(select 1 from public.worker_applications a where a.user_id=w and a.status='approved' and a.kyc_verified and a.training_verified) then raise exception 'Verified professional required';end if;
 insert into homehelp_private.worker_base_zones(worker_id,zone_id,max_metres) values(w,z,5000) on conflict(worker_id) do update set zone_id=excluded.zone_id,max_metres=least(homehelp_private.worker_base_zones.max_metres,5000),updated_at=now();
 insert into public.operations_audit(actor,action,target) values(uid,'prelaunch_base',w);return '{"ok":true}'::jsonb;
 elsif action='readiness' then
 select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'ready',homehelp_private.launch_ready(a.id))),'[]'::jsonb) into result from public.zones a where a.id in (select jsonb_array_elements_text(coalesce(payload->'zones','[]'::jsonb))::uuid);return result;
 else raise exception 'Unknown launch action';end if;
end;$$;
revoke all on function homehelp_private.launch_desk(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.launch_desk(text,jsonb) to authenticated;
create function public.homehelp_launch_desk(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.launch_desk(action,payload)$$;
revoke all on function public.homehelp_launch_desk(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_launch_desk(text,jsonb) to authenticated;
create or replace function homehelp_private.operations_plus(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; target uuid; worker uuid; hub uuid; z uuid; b public.bookings%rowtype; h homehelp_private.hubs%rowtype; state text; reason text; nm text; amount int; cap int; off int; q text; result jsonb; candidate homehelp_private.booking_offers%rowtype; pay integer; st timestamptz;
begin
 if uid is null then raise exception 'Authentication required';end if;
 ar:=coalesce(homehelp_private.current_role(),'');
 if action='my_contact' then
  select jsonb_build_object('full_name',coalesce(p.full_name,w.full_name,''),'phone',coalesce(p.phone,w.phone,''),'address',coalesce(p.address,'')) into result from auth.users u left join homehelp_private.contact_profiles p on p.user_id=u.id left join public.worker_applications w on w.user_id=u.id where u.id=uid;return coalesce(result,'{}'::jsonb);
 elsif action='save_contact' then
  if coalesce(length(trim(payload->>'full_name')),0) not between 2 and 100 or coalesce(payload->>'phone','') !~ '^[6-9][0-9]{9}$' or coalesce(length(trim(payload->>'address')),0) not between 10 and 500 then raise exception 'Enter valid contact details';end if;
  insert into homehelp_private.contact_profiles(user_id,full_name,phone,address) values(uid,trim(payload->>'full_name'),payload->>'phone',trim(payload->>'address')) on conflict(user_id) do update set full_name=excluded.full_name,phone=excluded.phone,address=excluded.address,updated_at=now();return '{"ok":true}'::jsonb;
 end if;
 if action='my_summary' then
  if not exists(select 1 from public.worker_applications where user_id=uid and status='approved') then raise exception 'Approved professional required';end if;
  select jsonb_build_object('completed',(select count(*) from public.bookings where worker_id=uid and status='completed'),'accepted',(select count(*) from homehelp_private.booking_offers where worker_id=uid and state='accepted'),'rating',(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'reviews',(select count(*) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=uid and b.status='completed'),'incentives_paise',(select coalesce(sum(amount_paise),0) from homehelp_private.worker_incentives where worker_id=uid),'hub',(select jsonb_build_object('name',h.name,'city',z.city,'pincode',z.pincode,'active',h.active) from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id join public.zones z on z.id=h.zone_id where m.worker_id=uid),'incentives',coalesce((select jsonb_agg(to_jsonb(i)) from (select booking_id,amount_paise,reason,created_at from homehelp_private.worker_incentives where worker_id=uid order by created_at desc limit 25)i),'[]'::jsonb)) into result;return result;
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));q:=left(trim(coalesce(payload->>'query','')),100);
 if action='orders' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select b.id,b.customer_id,u.email,coalesce(p.phone,nullif(u.phone,'')) as phone,coalesce(p.full_name,nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name','')) as customer_name,b.address,b.service_slug,b.minutes,b.status,b.starts_at,b.created_at,b.total_paise,b.mode,b.task_slugs,b.worker_id,w.full_name as worker_name,w.phone as worker_phone,wu.email as worker_email,cp.state as payment_state,z.city,z.pincode,coalesce(r.state,'automatic') as review_state,coalesce(r.reason,'') as review_reason,case when b.status='assigned' then coalesce((select d.accepted_at is not null from homehelp_private.dispatch_attempts d where d.booking_id=b.id and d.worker_id=b.worker_id order by d.id desc limit 1),true) else false end as worker_accepted from public.bookings b join auth.users u on u.id=b.customer_id left join homehelp_private.contact_profiles p on p.user_id=u.id join public.zones z on z.id=b.zone_id left join public.worker_applications w on w.user_id=b.worker_id left join auth.users wu on wu.id=b.worker_id left join homehelp_private.customer_collections cp on cp.booking_id=b.id left join homehelp_private.order_reviews r on r.booking_id=b.id where (q='' or position(lower(q) in lower(concat_ws(' ',u.email,u.phone,p.phone,p.full_name,u.raw_user_meta_data->>'full_name',b.address,b.id::text,z.city,z.pincode,b.service_slug,w.full_name,w.phone,wu.email)))>0) and (coalesce(payload->>'status','')='' or b.status=payload->>'status') order by b.created_at desc,b.id limit 25 offset off)x;return result;
 elsif action='review_order' then
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if state is null or state not in ('accepted','waiting','declined') or length(reason)>500 or (state<>'accepted' and length(reason)<3) then raise exception 'Choose valid action and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' then raise exception 'Only an unassigned request can be reviewed';end if;
  insert into homehelp_private.order_reviews values(target,state,reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  if state in ('waiting','declined') then update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=target and o.state='pending';end if;
  if state='declined' then update public.bookings set status='cancelled' where id=target;end if;
  if state='accepted' then delete from homehelp_private.dispatch_scan where booking_id=target;end if;
  insert into public.booking_events(booking_id,event,actor) values(target,'ops_'||state,uid);
 elsif action='eligible_workers' then
  target:=(payload->>'id')::uuid;
  select * into b from public.bookings where id=target and status='requested';
  if not found then raise exception 'Unassigned request required';end if;
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.phone,w.city from public.worker_applications w where homehelp_private.offer_eligible(b,w.user_id,greatest(b.starts_at,now())) and not exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=w.user_id) and not exists(select 1 from homehelp_private.booking_offers o where o.worker_id=w.user_id and o.state='pending' and o.booking_id<>b.id and o.expires_at>now()) and not exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=w.user_id and o.starts_at=b.starts_at and o.state='declined') order by w.created_at,w.user_id limit 50)x;return result;
 elsif action='staff_assign' then
  if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
  target:=(payload->>'id')::uuid;worker:=(payload->>'worker_id')::uuid;reason:=trim(coalesce(payload->>'reason',''));
  if coalesce((payload->>'consent_confirmed')::boolean,false) is not true or length(reason) not between 3 and 500 then raise exception 'Record actual worker consent and reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.status<>'requested' or b.starts_at<now()-interval '30 minutes' or b.starts_at>now()+interval '24 hours' then raise exception 'Request is not in the allocation window';end if;
  perform 1 from public.worker_applications where user_id=worker for update;
  if not found then raise exception 'Professional not found';end if;
  st:=greatest(b.starts_at,now());
  if not homehelp_private.offer_eligible(b,worker,st) or exists(select 1 from homehelp_private.dispatch_declines d where d.booking_id=b.id and d.worker_id=worker) or exists(select 1 from homehelp_private.booking_offers o where o.worker_id=worker and o.state='pending' and o.booking_id<>b.id and o.expires_at>now()) or exists(select 1 from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=worker and o.starts_at=b.starts_at and o.state='declined') then raise exception 'Worker no longer eligible; refresh candidates';end if;
  select floor(b.total_paise::numeric*share_bps/10000)::int into pay from public.professional_pay_rules where zone_id=b.zone_id and service_slug=b.service_slug and enabled for share;
  if pay is null then raise exception 'Compensation not configured';end if;
  select * into candidate from homehelp_private.booking_offers o where o.booking_id=b.id and o.worker_id=worker and o.state='pending' and o.expires_at>now() for update;
  if found and candidate.earning_paise is distinct from pay then raise exception 'Compensation changed; refresh offers';end if;
  update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=b.id and o.state='pending' and (candidate.id is null or o.id<>candidate.id);
  if candidate.id is not null then update homehelp_private.booking_offers o set state='accepted',responded_at=now() where o.id=candidate.id;
  else
   update homehelp_private.booking_offers o set state='expired',responded_at=now() where o.worker_id=worker and o.state='pending' and o.expires_at<=now();
   insert into homehelp_private.booking_offers(booking_id,worker_id,starts_at,expires_at,earning_paise,distance_metres,method,state,responded_at) values(b.id,worker,b.starts_at,now()+interval '2 minutes',pay,null,'declared_service_zone','accepted',now());
  end if;
  insert into homehelp_private.dispatch_attempts(booking_id,worker_id,distance_metres,method,accepted_at) values(b.id,worker,candidate.distance_metres,coalesce(candidate.method,'declared_service_zone'),clock_timestamp());
  insert into homehelp_private.order_reviews values(target,'accepted',reason,uid,now()) on conflict(booking_id) do update set state=excluded.state,reason=excluded.reason,actor=excluded.actor,updated_at=now();
  update public.bookings set worker_id=worker,status='assigned',starts_at=st where id=b.id;
  insert into public.booking_events(booking_id,event,actor) values(b.id,'worker_accepted',uid),(b.id,'staff_assigned',uid);
  insert into homehelp_private.staff_visit_log(booking_id,actor,action,reason) values(b.id,uid,'assign',reason);
  insert into homehelp_private.lifecycle_events(worker_id,kind,message) values(worker,'assignment','HomeHelp confirmed a visit with you. Open My visits to see the details.');
 elsif action='staff_visit' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'id')::uuid;state:=payload->>'state';reason:=trim(coalesce(payload->>'reason',''));
  if length(reason) not between 3 and 500 or coalesce((payload->>'consent_confirmed')::boolean,false) is not true then raise exception 'Confirm the real visit update and enter reason';end if;
  select * into b from public.bookings where id=target for update;
  if not found or b.worker_id is null then raise exception 'Assigned visit required';end if;
  if state='release' and b.status='assigned' then
   update public.bookings set status='requested',worker_id=null where id=b.id;
   update homehelp_private.booking_offers o set state='withdrawn',responded_at=now() where o.booking_id=b.id and o.worker_id=b.worker_id and o.state='accepted';
   delete from homehelp_private.dispatch_scan where booking_id=b.id;
  elsif (b.status='assigned' and state='en_route') or (b.status='en_route' and state='in_progress') or (b.status='in_progress' and state='completed') then
   update public.bookings set status=state where id=b.id;
  else raise exception 'Invalid visit transition';end if;
  insert into public.booking_events(booking_id,event,actor) values(b.id,'staff_'||state,uid);
  insert into homehelp_private.staff_visit_log(booking_id,actor,action,reason) values(b.id,uid,state,reason);
 elsif action='professional_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select w.id,w.user_id,w.full_name,u.email,coalesce(p.phone,w.phone) as phone,p.address,w.city,w.status,w.created_at,w.verified_skills from public.worker_applications w join auth.users u on u.id=w.user_id left join homehelp_private.contact_profiles p on p.user_id=w.user_id where q='' or position(lower(q) in lower(w.full_name||' '||coalesce(u.email,'')||' '||coalesce(p.phone,w.phone,'')))>0 order by w.created_at desc,w.id limit 25 offset off)x;return result;
 elsif action='customer_directory' then
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) into result from (select u.id,u.email,coalesce(p.phone,nullif(u.phone,'')) as phone,coalesce(p.full_name,nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name','')) as full_name,p.address,u.created_at,u.email_confirmed_at,(select count(*) from public.bookings b where b.customer_id=u.id) as bookings,(select max(b.created_at) from public.bookings b where b.customer_id=u.id) as last_booking from auth.users u left join homehelp_private.contact_profiles p on p.user_id=u.id where coalesce(u.raw_app_meta_data->>'role','customer')='customer' and (q='' or position(lower(q) in lower(coalesce(u.email,'')||' '||coalesce(u.phone,'')||' '||u.id::text))>0) order by u.created_at desc,u.id limit 25 offset off)x;return result;
 elsif action='customer_details' then
  target:=(payload->>'id')::uuid;
  if not exists(select 1 from auth.users u where u.id=target and coalesce(u.raw_app_meta_data->>'role','customer')='customer') then raise exception 'Customer not found';end if;
  select jsonb_build_object('addresses',coalesce((select jsonb_agg(to_jsonb(a)) from (select label,address from public.customer_addresses where user_id=target limit 25)a),'[]'::jsonb),'bookings',coalesce((select jsonb_agg(to_jsonb(b)) from (select id,service_slug,status,starts_at,total_paise from public.bookings where customer_id=target order by created_at desc limit 25)b),'[]'::jsonb)) into result;return result;
 elsif action='hubs' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select h.id,h.name,h.zone_id,h.capacity,h.active,z.city,z.pincode,(select count(*) from homehelp_private.hub_members m where m.hub_id=h.id) as members from homehelp_private.hubs h join public.zones z on z.id=h.zone_id order by z.city,h.name limit 100)x;return result;
 elsif action='save_hub' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  nm:=trim(payload->>'name');z:=(payload->>'zone_id')::uuid;cap:=(payload->>'capacity')::int;
  if coalesce(length(nm),0) not between 2 and 100 or cap is null or cap not between 1 and 5000 or not exists(select 1 from public.zones where id=z) then raise exception 'Invalid hub';end if;
  select * into h from homehelp_private.hubs where name=nm and zone_id=z for update;
  if found and (select count(*) from homehelp_private.hub_members where hub_id=h.id)>cap then raise exception 'Capacity below existing membership';end if;
  insert into homehelp_private.hubs(name,zone_id,capacity,active) values(nm,z,cap,coalesce((payload->>'active')::boolean,false)) on conflict(name,zone_id) do update set capacity=excluded.capacity,active=excluded.active returning id into target;
 elsif action='assign_hub' then
  worker:=(payload->>'worker_id')::uuid;hub:=(payload->>'hub_id')::uuid;target:=worker;
  if not exists(select 1 from public.worker_applications where user_id=worker and status='approved' for update) then raise exception 'Approved professional required';end if;
  if hub is null then delete from homehelp_private.hub_members where worker_id=worker;
  else
   select * into h from homehelp_private.hubs where id=hub for update;
   if not found or not h.active then raise exception 'Active hub required';end if;
   if not exists(select 1 from public.worker_applications w join public.zones z on lower(trim(w.city))=lower(trim(z.city)) where w.user_id=worker and z.id=h.zone_id) then raise exception 'Worker and hub cities must match';end if;
   if (select count(*) from homehelp_private.hub_members where hub_id=hub and worker_id<>worker)>=h.capacity then raise exception 'Hub capacity reached';end if;
   insert into homehelp_private.hub_members(worker_id,hub_id) values(worker,hub) on conflict(worker_id) do update set hub_id=excluded.hub_id,assigned_at=now();
  end if;
 elsif action='performance' then
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select w.user_id,w.full_name,w.city,(select h.name from homehelp_private.hub_members m join homehelp_private.hubs h on h.id=m.hub_id where m.worker_id=w.user_id) as hub_name,(select count(*) from public.bookings b where b.worker_id=w.user_id and b.status='completed') as completed,(select round(avg(r.rating)::numeric,2) from public.booking_reviews r join public.bookings b on b.id=r.booking_id where b.worker_id=w.user_id and b.status='completed') as rating,(select coalesce(sum(i.amount_paise),0) from homehelp_private.worker_incentives i where i.worker_id=w.user_id) as incentives_paise from public.worker_applications w where w.status='approved' and (q='' or position(lower(q) in lower(w.full_name||' '||w.city))>0) order by w.created_at desc,w.user_id limit 25 offset off)x;return result;
 elsif action='award_incentive' then
  if ar<>'super_admin' then raise exception 'Super admin permission required';end if;
  target:=(payload->>'booking_id')::uuid;amount:=(payload->>'amount_paise')::int;reason:=trim(payload->>'reason');
  select * into b from public.bookings where id=target and status='completed' for update;
  if not found or b.worker_id is null or amount is null or amount not between 1 and 1000000 or coalesce(length(reason),0) not between 3 and 300 then raise exception 'Completed visit and valid incentive required';end if;
  insert into homehelp_private.worker_incentives(worker_id,booking_id,amount_paise,reason,actor) values(b.worker_id,target,amount,reason,uid);
 else raise exception 'Unknown operations action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'ops_plus_'||action,target);return '{"ok":true}'::jsonb;
end;$$;

