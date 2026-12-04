alter table public.booking_reviews add column share_requested_at timestamptz;
create table public.public_testimonials (
 id uuid primary key references public.booking_reviews(id) on delete cascade,
 rating integer not null check(rating between 1 and 5),
 comment text not null check(length(trim(comment)) between 1 and 1000),
 created_at timestamptz not null default now()
);
alter table public.public_testimonials enable row level security;
revoke all on public.public_testimonials from public,anon,authenticated;
grant select on public.public_testimonials to anon,authenticated;
create policy testimonials_public_read on public.public_testimonials for select to anon,authenticated using(true);
create function homehelp_private.review_publication(action text,target uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); role_name text:=homehelp_private.current_role(); v public.booking_reviews%rowtype; result jsonb;
begin
 if uid is null then raise exception 'Authentication required';end if;
 if action='share' or action='withdraw' then
 select r.* into v from public.booking_reviews r join public.bookings b on b.id=r.booking_id where r.booking_id=target and r.customer_id=uid and b.customer_id=uid and b.status='completed' for update of r;
 if not found then raise exception 'Completed own review required';end if;
 if action='share' then
 if length(trim(v.comment))=0 then raise exception 'Review comment required';end if;
 update public.booking_reviews set share_requested_at=now() where id=v.id;
 else update public.booking_reviews set share_requested_at=null where id=v.id;delete from public.public_testimonials where id=v.id;
 end if;
 return '{"ok":true}'::jsonb;
 end if;
 if role_name is distinct from 'super_admin' then raise exception 'Super admin permission required';end if;
 if action='list' then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into result from (select r.id,r.rating,r.comment,r.created_at,(t.id is not null) published from public.booking_reviews r left join public.public_testimonials t on t.id=r.id where r.share_requested_at is not null order by r.created_at desc limit 100)x;
 return result;
 elsif action='publish' then
 select r.* into v from public.booking_reviews r join public.bookings b on b.id=r.booking_id where r.id=target and r.share_requested_at is not null and b.status='completed' and b.customer_id=r.customer_id for update of r;
 if not found or length(trim(v.comment))=0 then raise exception 'Consented completed review required';end if;
 insert into public.public_testimonials(id,rating,comment,created_at) values(v.id,v.rating,v.comment,v.created_at) on conflict(id) do nothing;
 elsif action='unpublish' then delete from public.public_testimonials where id=target;
 else raise exception 'Unknown review operation';end if;
 insert into public.operations_audit(actor,action,target) values(uid,'review_'||action,target);
 return '{"ok":true}'::jsonb;
end;$$;
revoke all on function homehelp_private.review_publication(text,uuid) from public,anon,authenticated;
grant execute on function homehelp_private.review_publication(text,uuid) to authenticated;
create function public.homehelp_review_publication(action text,target uuid default null) returns jsonb language sql security invoker set search_path='' as $$select homehelp_private.review_publication(action,target)$$;
revoke all on function public.homehelp_review_publication(text,uuid) from public,anon,authenticated;
grant execute on function public.homehelp_review_publication(text,uuid) to authenticated;
