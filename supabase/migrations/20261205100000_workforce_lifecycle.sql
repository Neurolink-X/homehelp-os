-- Safety reports and prelaunch planning; no change to existing dispatch eligibility or approval gates.
create function public.homehelp_workforce(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ar text; worker public.worker_applications%rowtype; target uuid; issue text; kind text; title_text text; result jsonb; st timestamptz; en timestamptz; zone uuid; off integer; needle text; filter_status text;
begin
 if uid is null then raise exception 'Authentication required';end if;
 select coalesce(raw_app_meta_data->>'role','customer') into ar from auth.users where id=uid and email_confirmed_at is not null;
 if not found then raise exception 'Verified account required';end if;
 if action in ('my_incidents','report_safety') then
  if not exists(select 1 from public.worker_applications where user_id=uid) then raise exception 'Professional application required';end if;
  if action='my_incidents' then
   select coalesce(jsonb_agg(to_jsonb(i) order by i.created_at desc),'[]'::jsonb) into result from (select id,title,status,created_at from homehelp_private.incidents where actor=uid and title like 'Professional safety:%' order by created_at desc limit 50)i;return result;
  end if;
  target:=(payload->>'request_id')::uuid;kind:=payload->>'kind';issue:=trim(payload->>'description');
  if target is null or kind is null or kind not in ('unsafe_work','harassment','injury','other') or coalesce(length(issue),0) not between 5 and 1800 then raise exception 'Valid safety report required';end if;
  title_text:='Professional safety: '||replace(kind,'_',' ');
  insert into homehelp_private.incidents(id,title,description,severity,actor) values(target,title_text,issue,case when kind in ('injury','unsafe_work','harassment') then 'high' else 'medium' end,uid) on conflict(id) do nothing;
  if not exists(select 1 from homehelp_private.incidents where id=target and actor=uid and title=title_text and description=issue) then raise exception 'Report reference conflict';end if;
  return jsonb_build_object('id',target);
 end if;
 if ar not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action='directory' then
  off:=greatest(0,least(100000,coalesce((payload->>'offset')::int,0)));needle:=left(trim(coalesce(payload->>'query','')),100);filter_status:=coalesce(payload->>'status','');
  if filter_status not in ('','pending','approved','rejected') then raise exception 'Invalid filter';end if;
  select coalesce(jsonb_agg(to_jsonb(w) order by w.created_at desc,w.id),'[]'::jsonb) into result from (select id,user_id,full_name,city,status,kyc_verified,training_verified,created_at from public.worker_applications where (filter_status='' or status=filter_status) and (needle='' or position(lower(needle) in lower(full_name))>0 or position(lower(needle) in lower(city))>0) order by created_at desc,id limit 25 offset off)w;return result;
 elsif action='reopen' then
  target:=(payload->>'id')::uuid;
  update public.worker_applications set status='pending',kyc_verified=false,training_verified=false,training_passed_at=null,kyc_reviewed_at=null,training_reviewed_at=null,verified_skills='{}' where id=target and status='rejected';
  if not found then raise exception 'Rejected application required';end if;
 elsif action='plan_shift' then
  target:=(payload->>'worker_id')::uuid;zone:=(payload->>'zone_id')::uuid;st:=(payload->>'from')::timestamptz;en:=(payload->>'until')::timestamptz;
  select * into worker from public.worker_applications where user_id=target and status='approved' and kyc_verified and training_verified for update;
  if not found then raise exception 'Approved professional required';end if;
  if st is null or en is null or st<now() or st>now()+interval '30 days' or en<=st or en>st+interval '12 hours' or not exists(select 1 from public.zones where id=zone) then raise exception 'Invalid planned shift';end if;
  insert into public.professional_slots(worker_id,zone_id,available_from,available_until) values(target,zone,st,en);
 else raise exception 'Unknown workforce action';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'workforce_'||action,target);
 return '{"ok":true}'::jsonb;
end;$$;
revoke all on function public.homehelp_workforce(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_workforce(text,jsonb) to authenticated;
