create extension if not exists pg_cron;
create table public.locality_requests (
 id uuid primary key default gen_random_uuid(), user_id uuid not null default auth.uid() references auth.users(id), city text not null check(length(trim(city)) between 2 and 100), pincode text not null check(pincode ~ '^[1-9][0-9]{5}$'), created_at timestamptz not null default now(), unique(user_id,pincode)
);
alter table public.locality_requests enable row level security;
revoke all on public.locality_requests from anon,authenticated;
grant select on public.locality_requests to authenticated;
grant insert(city,pincode) on public.locality_requests to authenticated;
create policy locality_read on public.locality_requests for select to authenticated using(user_id=(select auth.uid()) or (select auth.jwt()->'app_metadata'->>'role') in ('admin','super_admin'));
create policy locality_insert on public.locality_requests for insert to authenticated with check(user_id=(select auth.uid()));
create index locality_user on public.locality_requests(user_id);
create table public.operations_audit (
 id bigint generated always as identity primary key, actor uuid references auth.users(id), action text not null, target uuid, created_at timestamptz not null default now()
);
alter table public.operations_audit enable row level security;
revoke all on public.operations_audit from anon,authenticated;
grant select on public.operations_audit to authenticated;
create policy audit_read on public.operations_audit for select to authenticated using((select auth.jwt()->'app_metadata'->>'role')='super_admin');
create or replace function public.homehelp_operation(action text,target uuid default null,value text default null,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$ select homehelp_private.operation(action,target,value,payload) $$;
create function homehelp_private.audit_op(action text,target uuid default null,value text default null,payload jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 result:=homehelp_private.operation(action,target,value,payload);
 insert into public.operations_audit(actor,action,target) values(auth.uid(),action,target); return result;
end; $$;
revoke all on function homehelp_private.audit_op(text,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function homehelp_private.audit_op(text,uuid,text,jsonb) to authenticated;
create or replace function public.homehelp_operation(action text,target uuid default null,value text default null,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$ select homehelp_private.audit_op(action,target,value,payload) $$;
revoke execute on function homehelp_private.operation(text,uuid,text,jsonb) from authenticated;
create function homehelp_private.run_jobs() returns void language plpgsql security invoker set search_path='' as $$ begin perform homehelp_private.repeat_visits(); perform homehelp_private.dispatch(); end; $$;
revoke all on function homehelp_private.run_jobs() from public,anon,authenticated;
select cron.schedule('homehelp-booking-operations','* * * * *','select homehelp_private.run_jobs();');
