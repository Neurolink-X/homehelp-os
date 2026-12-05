-- Recruitment invitations are not authentication credentials. Only the intended verified account can claim one.
create table homehelp_private.recruitment_invites(
 id uuid primary key default gen_random_uuid(),
 name text not null check(length(name) between 2 and 100),
 email text not null check(length(email) between 3 and 254),
 city text not null check(length(city) between 2 and 100),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 expires_at timestamptz not null default (now()+interval '14 days'),
 revoked_at timestamptz,
 application_id uuid unique references public.worker_applications(id)
);
revoke all on homehelp_private.recruitment_invites from public,anon,authenticated;
create index recruitment_invite_email_idx on homehelp_private.recruitment_invites(email,created_at desc);
create function public.homehelp_recruitment(action text,payload jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); actor_role text; candidate homehelp_private.recruitment_invites%rowtype; result jsonb; aid uuid; mail text; nm text; town text; off integer;
begin
 if uid is null then raise exception 'Authentication required';end if;
 select coalesce(raw_app_meta_data->>'role','customer'),lower(email) into actor_role,mail from auth.users where id=uid and email_confirmed_at is not null;
 if not found then raise exception 'Verified account required';end if;
 if action='submit' then
  select * into candidate from homehelp_private.recruitment_invites where id=(payload->>'invite')::uuid for update;
  if not found or candidate.email is distinct from mail or candidate.revoked_at is not null or candidate.expires_at<=now() then raise exception 'Invitation not valid for this verified account';end if;
  if candidate.application_id is not null then
   if exists(select 1 from public.worker_applications where id=candidate.application_id and user_id=uid) then return jsonb_build_object('id',candidate.application_id);end if;
   raise exception 'Invitation already claimed';
  end if;
  if coalesce(length(trim(payload->>'full_name')),0) not between 2 and 100 or coalesce(length(trim(payload->>'city')),0) not between 2 and 100 or coalesce(length(trim(payload->>'skills')),0) not between 2 and 1000 or coalesce(payload->>'phone','') !~ '^[6-9][0-9]{9} values(uid,trim(payload->>'full_name'),trim(payload->>'phone'),trim(payload->>'city'),trim(payload->>'skills')) on conflict(user_id) do nothing returning id into aid;
  if aid is null then select id into aid from public.worker_applications where user_id=uid;end if;
  update homehelp_private.recruitment_invites set application_id=aid where id=candidate.id;
  return jsonb_build_object('id',aid);
 end if;
 if actor_role not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action='create' then
  nm:=trim(payload->>'name');town:=trim(payload->>'city');mail:=lower(trim(payload->>'email'));
  if mail is null or mail !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' then raise exception 'Valid candidate email required';end if;
  perform pg_advisory_xact_lock(hashtext('homehelp-recruitment:'||mail)::bigint);
  if exists(select 1 from homehelp_private.recruitment_invites where email=mail and revoked_at is null and application_id is null and expires_at>now()) then raise exception 'An active invitation already exists for this email';end if;
  insert into homehelp_private.recruitment_invites(name,email,city,created_by) values(nm,mail,town,uid) returning id into aid;
  return jsonb_build_object('id',aid);
 elsif action='list' then
  off:=greatest(0,least(100000,coalesce((payload->>'offset')::integer,0)));
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc,r.id),'[]'::jsonb) into result from (select id,name,email,city,created_at,expires_at,case when application_id is not null then 'claimed' when revoked_at is not null then 'revoked' when expires_at<=now() then 'expired' else 'open' end as status from homehelp_private.recruitment_invites order by created_at desc,id limit 25 offset off)r;
  return result;
 elsif action='revoke' then
  update homehelp_private.recruitment_invites set revoked_at=now() where id=(payload->>'id')::uuid and application_id is null and revoked_at is null;
  if not found then raise exception 'Unclaimed invitation required';end if;
  return '{"ok":true}'::jsonb;
 else raise exception 'Unknown recruitment action';end if;
end;$$;
revoke all on function public.homehelp_recruitment(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_recruitment(text,jsonb) to authenticated;
 then raise exception 'Complete valid professional profile required';end if;
  insert into public.worker_applications(user_id,full_name,phone,city,skills) values(uid,trim(payload->>'full_name'),trim(payload->>'phone'),trim(payload->>'city'),trim(payload->>'skills')) on conflict(user_id) do nothing returning id into aid;
  if aid is null then select id into aid from public.worker_applications where user_id=uid;end if;
  update homehelp_private.recruitment_invites set application_id=aid where id=candidate.id;
  return jsonb_build_object('id',aid);
 end if;
 if actor_role not in ('admin','super_admin') then raise exception 'Admin permission required';end if;
 if action='create' then
  nm:=trim(payload->>'name');town:=trim(payload->>'city');mail:=lower(trim(payload->>'email'));
  if mail is null or mail !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' then raise exception 'Valid candidate email required';end if;
  perform pg_advisory_xact_lock(hashtext('homehelp-recruitment:'||mail)::bigint);
  if exists(select 1 from homehelp_private.recruitment_invites where email=mail and revoked_at is null and application_id is null and expires_at>now()) then raise exception 'An active invitation already exists for this email';end if;
  insert into homehelp_private.recruitment_invites(name,email,city,created_by) values(nm,mail,town,uid) returning id into aid;
  return jsonb_build_object('id',aid);
 elsif action='list' then
  off:=greatest(0,least(100000,coalesce((payload->>'offset')::integer,0)));
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc,r.id),'[]'::jsonb) into result from (select id,name,email,city,created_at,expires_at,case when application_id is not null then 'claimed' when revoked_at is not null then 'revoked' when expires_at<=now() then 'expired' else 'open' end as status from homehelp_private.recruitment_invites order by created_at desc,id limit 25 offset off)r;
  return result;
 elsif action='revoke' then
  update homehelp_private.recruitment_invites set revoked_at=now() where id=(payload->>'id')::uuid and application_id is null and revoked_at is null;
  if not found then raise exception 'Unclaimed invitation required';end if;
  return '{"ok":true}'::jsonb;
 else raise exception 'Unknown recruitment action';end if;
end;$$;
revoke all on function public.homehelp_recruitment(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_recruitment(text,jsonb) to authenticated;
