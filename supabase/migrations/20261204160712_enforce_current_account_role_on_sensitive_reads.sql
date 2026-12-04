create function homehelp_private.current_role() returns text language sql stable security definer set search_path='' as $$
 select coalesce((select raw_app_meta_data->>'role' from auth.users where id=auth.uid()),'')
$$;
revoke all on function homehelp_private.current_role() from public,anon,authenticated;
grant execute on function homehelp_private.current_role() to authenticated;
alter policy booking_read on public.bookings using(customer_id=(select auth.uid()) or worker_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
alter policy worker_read on public.worker_applications using(user_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
alter policy support_read on public.support_tickets using(user_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
alter policy slots_read on public.professional_slots using(worker_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
alter policy locality_read on public.locality_requests using(user_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
alter policy audit_read on public.operations_audit using((select homehelp_private.current_role())='super_admin');
alter policy review_read on public.booking_reviews using(customer_id=(select auth.uid()) or (select homehelp_private.current_role()) in ('admin','super_admin'));
