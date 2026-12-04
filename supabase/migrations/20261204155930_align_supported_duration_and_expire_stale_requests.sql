alter table public.bookings add constraint homehelp_supported_duration check(minutes in (30,60,90,120,180));
alter table public.zones add constraint homehelp_valid_city check(length(trim(city)) between 2 and 100);
create or replace function homehelp_private.run_jobs() returns void language plpgsql security invoker set search_path='' as $$
begin
 update public.bookings set status='cancelled',repeat_enabled=false where status='requested' and starts_at<now()-interval '30 minutes';
 perform homehelp_private.repeat_visits();
 perform homehelp_private.dispatch();
end; $$;
revoke all on function homehelp_private.run_jobs() from public,anon,authenticated;
