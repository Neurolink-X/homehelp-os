alter table public.public_testimonials add column service_slug text references public.services(slug);
update public.public_testimonials t set service_slug=b.service_slug from public.booking_reviews r join public.bookings b on b.id=r.booking_id where r.id=t.id;
alter table public.public_testimonials alter column service_slug set not null;
create or replace function homehelp_private.testimonial_service_scope() returns trigger language plpgsql security definer set search_path='' as $$
begin
 select b.service_slug into new.service_slug from public.booking_reviews r join public.bookings b on b.id=r.booking_id where r.id=new.id and r.share_requested_at is not null and b.status='completed' and b.customer_id=r.customer_id and r.rating=new.rating and r.comment=new.comment;
 if not found then raise exception 'Consented completed review required';end if;
 return new;
end;$$;
revoke all on function homehelp_private.testimonial_service_scope() from public,anon,authenticated;
create trigger testimonial_service_scope before insert or update on public.public_testimonials for each row execute function homehelp_private.testimonial_service_scope();
create index public_testimonials_service_created_idx on public.public_testimonials(service_slug,created_at desc);
create view public.public_service_ratings with (security_invoker=true) as select service_slug, count(*) as review_count, round(avg(rating)::numeric,1) as average_rating from public.public_testimonials group by service_slug;
revoke all on public.public_service_ratings from public,anon,authenticated;
grant select on public.public_service_ratings to anon,authenticated;