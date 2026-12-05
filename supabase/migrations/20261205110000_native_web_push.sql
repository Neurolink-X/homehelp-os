-- Opt-in Web Push; no private details in notification payloads. The sender is idle unless work is queued.
create extension if not exists pg_net with schema extensions;
select vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'homehelp_push_cron','Internal HomeHelp push scheduler token');
create table homehelp_private.push_settings(singleton boolean primary key default true check(singleton),public_key text not null,private_key_id uuid not null);
create table homehelp_private.push_subscriptions(id uuid primary key default gen_random_uuid(),worker_id uuid not null references auth.users(id),endpoint text not null unique,p256dh text not null,auth_key text not null,created_at timestamptz not null default now(),active boolean not null default true);
create table homehelp_private.push_deliveries(event_id bigint not null references homehelp_private.lifecycle_events(id),subscription_id uuid not null references homehelp_private.push_subscriptions(id),attempts int not null default 0,available_at timestamptz not null default now(),state text not null default 'pending' check(state in ('pending','sent','failed')),primary key(event_id,subscription_id));
create index push_delivery_ready_idx on homehelp_private.push_deliveries(available_at) where state='pending';
create index push_subscription_worker_idx on homehelp_private.push_subscriptions(worker_id) where active;
alter table homehelp_private.push_settings enable row level security;
alter table homehelp_private.push_subscriptions enable row level security;
alter table homehelp_private.push_deliveries enable row level security;
revoke all on homehelp_private.push_settings,homehelp_private.push_subscriptions,homehelp_private.push_deliveries from public,anon,authenticated;
create function homehelp_private.enqueue_push() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into homehelp_private.push_deliveries(event_id,subscription_id) select new.id,s.id from homehelp_private.push_subscriptions s where s.worker_id=new.worker_id and s.active on conflict do nothing;
 return new;
end;$$;
revoke all on function homehelp_private.enqueue_push() from public,anon,authenticated;
create trigger enqueue_push_notice after insert on homehelp_private.lifecycle_events for each row execute function homehelp_private.enqueue_push();
create function homehelp_private.push_registration(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); ep text:=payload->>'endpoint'; result jsonb;
begin
 if uid is null then raise exception 'Authentication required';end if;
 if action='disable' then update homehelp_private.push_subscriptions set active=false where worker_id=uid and endpoint=ep;return '{"ok":true}'::jsonb;end if;
 if not exists(select 1 from public.worker_applications where user_id=uid) then raise exception 'Professional application required';end if;
 if action='config' then select jsonb_build_object('public_key',public_key) into result from homehelp_private.push_settings;return coalesce(result,'{}'::jsonb);
 elsif action='enable' then
  if not exists(select 1 from homehelp_private.push_settings) then raise exception 'Push service not ready';end if;
  if ep is null or length(ep)>2048 or ep !~ '^https://(fcm[.]googleapis[.]com|updates[.]push[.]services[.]mozilla[.]com|web[.]push[.]apple[.]com)/' or coalesce(payload->>'p256dh','') !~ '^[A-Za-z0-9_-]{87}$' or coalesce(payload->>'auth','') !~ '^[A-Za-z0-9_-]{22}$' then raise exception 'Unsupported browser push subscription';end if;
  perform 1 from public.worker_applications where user_id=uid for update;
  if (select count(*) from homehelp_private.push_subscriptions where worker_id=uid and active and endpoint<>ep)>=5 then raise exception 'Device limit reached';end if;
  insert into homehelp_private.push_subscriptions(worker_id,endpoint,p256dh,auth_key) values(uid,ep,payload->>'p256dh',payload->>'auth') on conflict(endpoint) do update set worker_id=excluded.worker_id,p256dh=excluded.p256dh,auth_key=excluded.auth_key,active=true,created_at=now();
  return '{"ok":true}'::jsonb;
 else raise exception 'Unknown push action';end if;
end;$$;
revoke all on function homehelp_private.push_registration(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.push_registration(text,jsonb) to authenticated;
create function public.homehelp_push_registration(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.push_registration(action,payload)$$;
revoke all on function public.homehelp_push_registration(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_push_registration(text,jsonb) to authenticated;
-- Service-role only RPC; even a valid user JWT cannot claim or read the push queue.
create function homehelp_private.push_service(action text,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare secret text; result jsonb; eid bigint; sid uuid; outcome text;
begin
 select decrypted_secret into secret from vault.decrypted_secrets where name='homehelp_push_cron';
 if secret is null or payload->>'secret' is distinct from secret then raise exception 'Not authorized';end if;
 if action='config' then
  select jsonb_build_object('public_key',p.public_key,'private_key',v.decrypted_secret) into result from homehelp_private.push_settings p join vault.decrypted_secrets v on v.id=p.private_key_id;return coalesce(result,'{}'::jsonb);
 elsif action='initialize' then
  perform pg_advisory_xact_lock(173302,905);
  if not exists(select 1 from homehelp_private.push_settings) then
   if coalesce(payload->>'public_key','') !~ '^[A-Za-z0-9_-]{87}$' or coalesce(payload->>'private_key','') !~ '^[A-Za-z0-9_-]{43}$' then raise exception 'Invalid push key';end if;
   insert into homehelp_private.push_settings(public_key,private_key_id) values(payload->>'public_key',vault.create_secret(payload->>'private_key','homehelp_vapid_private','Web Push signing key'));
  end if;
  return '{"ok":true}'::jsonb;
 elsif action='claim' then
  update homehelp_private.push_deliveries d set state='failed' where d.state='pending' and (d.attempts>=3 or exists(select 1 from homehelp_private.lifecycle_events e where e.id=d.event_id and (e.created_at<now()-interval '1 day' or (e.kind='offer' and e.created_at<now()-interval '90 seconds'))) or not exists(select 1 from homehelp_private.push_subscriptions s join homehelp_private.lifecycle_events e on e.id=d.event_id where s.id=d.subscription_id and s.active and s.worker_id=e.worker_id and s.created_at<=e.created_at));
  with pick as (select d.event_id,d.subscription_id from homehelp_private.push_deliveries d where d.state='pending' and d.available_at<=now() order by d.available_at limit 20 for update skip locked),claimed as (update homehelp_private.push_deliveries d set attempts=d.attempts+1,available_at=now()+interval '30 seconds' from pick p where d.event_id=p.event_id and d.subscription_id=p.subscription_id returning d.event_id,d.subscription_id,d.attempts)
  select coalesce(jsonb_agg(jsonb_build_object('event_id',c.event_id,'subscription_id',c.subscription_id,'attempt',c.attempts,'kind',e.kind,'endpoint',s.endpoint,'p256dh',s.p256dh,'auth',s.auth_key)),'[]'::jsonb) into result from claimed c join homehelp_private.lifecycle_events e on e.id=c.event_id join homehelp_private.push_subscriptions s on s.id=c.subscription_id;return result;
 elsif action='finish' then
  eid:=(payload->>'event_id')::bigint;sid:=(payload->>'subscription_id')::uuid;outcome:=payload->>'outcome';
  if outcome not in ('sent','retry','gone','failed') then raise exception 'Invalid outcome';end if;
  update homehelp_private.push_deliveries d set state=case when outcome='sent' then 'sent' when outcome='retry' and attempts<3 then 'pending' else 'failed' end,available_at=now()+interval '15 seconds' where d.event_id=eid and d.subscription_id=sid and d.state='pending' and d.attempts=(payload->>'attempt')::int;
  if found and outcome='gone' then update homehelp_private.push_subscriptions set active=false where id=sid;end if;
  return '{"ok":true}'::jsonb;
 else raise exception 'Unknown push service action';end if;
end;$$;
revoke all on function homehelp_private.push_service(text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.push_service(text,jsonb) to service_role;
grant usage on schema homehelp_private to service_role;
create function public.homehelp_push_service(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.push_service(action,payload)$$;
revoke all on function public.homehelp_push_service(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_push_service(text,jsonb) to service_role;
create function homehelp_private.run_push_scheduler() returns bigint language plpgsql security definer set search_path='' as $$
declare result bigint;
begin
 if exists(select 1 from homehelp_private.push_settings) and not exists(select 1 from homehelp_private.push_deliveries where state='pending' and available_at<=now()) then return null;end if;
 select net.http_post(url:='https://sapwfzxaflwpxliwixxn.supabase.co/functions/v1/homehelp-push',headers:=jsonb_build_object('Content-Type','application/json','X-HomeHelp-Scheduler',(select decrypted_secret from vault.decrypted_secrets where name='homehelp_push_cron')),body:='{}'::jsonb,timeout_milliseconds:=25000) into result;
 return result;
end;$$;
revoke all on function homehelp_private.run_push_scheduler() from public,anon,authenticated;
select cron.schedule('homehelp-web-push','30 seconds','select homehelp_private.run_push_scheduler()');
