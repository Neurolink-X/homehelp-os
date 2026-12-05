alter function public.homehelp_recruitment(text,jsonb) set schema homehelp_private;
alter function public.homehelp_workforce(text,jsonb) set schema homehelp_private;
create function public.homehelp_recruitment(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.homehelp_recruitment(action,payload)$$;
create function public.homehelp_workforce(action text,payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.homehelp_workforce(action,payload)$$;
revoke all on function public.homehelp_recruitment(text,jsonb),public.homehelp_workforce(text,jsonb) from public,anon,authenticated;
grant execute on function public.homehelp_recruitment(text,jsonb),public.homehelp_workforce(text,jsonb) to authenticated;
