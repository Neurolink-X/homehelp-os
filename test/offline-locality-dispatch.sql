-- Run only against a disposable/staging database with proposed migration applied.
BEGIN;
create function homehelp_private.test_dispatch_failure() returns trigger language plpgsql as $testtrigger$ begin if new.status='assigned' and new.id::text=current_setting('homehelp.test_failed_booking',true) then raise exception 'Synthetic failure'; end if; return new; end; $testtrigger$;
create trigger zz_test_dispatch_failure before update on public.bookings for each row execute function homehelp_private.test_dispatch_failure();
do $test$
declare c uuid:=gen_random_uuid(); w1 uuid:=gen_random_uuid(); w2 uuid:=gen_random_uuid(); w3 uuid:=gen_random_uuid(); za uuid:=gen_random_uuid(); zb uuid:=gen_random_uuid(); zc uuid:=gen_random_uuid(); bid uuid:=gen_random_uuid(); other_bid uuid:=gen_random_uuid(); timeout_bid uuid:=gen_random_uuid(); later_bid uuid:=gen_random_uuid(); chosen uuid; rejected boolean:=false;
begin
 insert into auth.users(id,email,raw_app_meta_data) values(c,c||'@example.invalid','{"role":"customer"}'),(w1,w1||'@example.invalid','{}'),(w2,w2||'@example.invalid','{}'),(w3,w3||'@example.invalid','{}');
 insert into public.zones(id,city,pincode,enabled) values(za,'Rollback fixture city','998971',true),(zb,'Rollback fixture city','998972',true),(zc,'Rollback fixture city','998973',true);
 insert into public.service_prices(zone_id,service_slug,minutes,price_paise,enabled) values(za,'sweep-mop',60,10000,true);
 insert into public.professional_pay_rules(zone_id,service_slug,share_bps,enabled) values(za,'sweep-mop',7000,true);
 insert into public.worker_applications(user_id,full_name,phone,city,skills,status,verified_skills,kyc_verified,training_verified,training_passed_at) values
 (w1,'Fixture near','9999999991','Rollback fixture city','sweep-mop','approved',array['sweep-mop'],true,true,now()),
 (w2,'Fixture far','9999999992','Rollback fixture city','sweep-mop','approved',array['sweep-mop'],true,true,now()),
 (w3,'Fixture wrong skill','9999999993','Rollback fixture city','dust-wipe','approved',array['dust-wipe'],true,true,now());
 insert into homehelp_private.worker_base_zones(worker_id,zone_id) values(w1,zb),(w2,zc),(w3,za);
 insert into homehelp_private.locality_distances(zone_a,zone_b,metres) values(least(za,zb),greatest(za,zb),1500),(least(za,zc),greatest(za,zc),4000);
 insert into public.professional_slots(worker_id,zone_id,available_from,available_until)
 select x,za,now()-interval '1 minute',now()+interval '4 hours' from unnest(array[w1,w2,w3]) x;
 perform set_config('request.jwt.claim.sub',c::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);
 insert into public.bookings(id,customer_id,service_slug,zone_id,mode,starts_at,minutes,address,total_paise,expected_price_paise,request_key)
 values(bid,c,'sweep-mop',za,'scheduled',now()+interval '1 hour',60,'Rollback fixture address',10000,10000,gen_random_uuid());
 insert into public.bookings(id,customer_id,service_slug,zone_id,mode,starts_at,minutes,address,total_paise,expected_price_paise,request_key)
 values(other_bid,c,'sweep-mop',za,'scheduled',now()+interval '2 hours',60,'Rollback fixture address',10000,10000,gen_random_uuid());
 perform set_config('homehelp.test_failed_booking',bid::text,true);
 perform homehelp_private.dispatch();
 if not exists(select 1 from homehelp_private.dispatch_recovery where booking_id=bid and stage='allocation' and failures=1 and next_retry_at>now()) then raise exception 'Missing failure isolation/backoff'; end if;
 if (select status from public.bookings where id=other_bid)<>'assigned' then raise exception 'Unrelated booking blocked'; end if;
 perform homehelp_private.dispatch();
 if (select failures from homehelp_private.dispatch_recovery where booking_id=bid and stage='allocation')<>1 then raise exception 'Backoff bypassed'; end if;
 begin perform homehelp_private.locality_dispatch_control('retry_recovery',jsonb_build_object('booking_id',bid)); exception when others then rejected:=true; end;
 if not rejected then raise exception 'Customer retry privilege'; end if;
 rejected:=false;
 perform set_config('homehelp.test_failed_booking','',true);
 update homehelp_private.dispatch_recovery set next_retry_at=now() where booking_id=bid;
 update public.bookings set status='cancelled' where id=other_bid;
 perform homehelp_private.dispatch();
 if exists(select 1 from homehelp_private.dispatch_recovery where booking_id=bid and stage='allocation') then raise exception 'Recovery did not clear'; end if;
 select worker_id into chosen from public.bookings where id=bid;
 if chosen is distinct from w1 then raise exception 'nearest eligible worker was not selected'; end if;
 rejected:=false;
 begin update public.bookings set status='en_route' where id=bid; exception when others then rejected:=true; end;
 if not rejected then raise exception 'Unaccepted assignment advanced'; end if;
 rejected:=false;
 begin perform homehelp_private.locality_dispatch_control('decline',jsonb_build_object('booking_id',bid)); exception when others then rejected:=true; end;
 if not rejected then raise exception 'outsider decline permitted'; end if;
 perform set_config('request.jwt.claim.sub',w1::text,true); perform set_config('request.jwt.claims',jsonb_build_object('sub',w1,'role','authenticated')::text,true);
 perform homehelp_private.locality_dispatch_control('decline',jsonb_build_object('booking_id',bid));
 perform homehelp_private.dispatch();
 select worker_id into chosen from public.bookings where id=bid;
 if chosen is distinct from w2 then raise exception 'declined worker selected again or fallback failed'; end if;
 perform set_config('request.jwt.claim.sub',w2::text,true); perform set_config('request.jwt.claims',jsonb_build_object('sub',w2,'role','authenticated')::text,true);
 perform homehelp_private.locality_dispatch_control('accept',jsonb_build_object('booking_id',bid));
 perform homehelp_private.locality_dispatch_control('accept',jsonb_build_object('booking_id',bid));
 if (select count(*) from public.booking_events where booking_id=bid and event='worker_accepted')<>1 then raise exception 'accept not idempotent'; end if;
 if not exists(select 1 from homehelp_private.dispatch_attempts where booking_id=bid and worker_id=w2 and accepted_at is not null) then raise exception 'Assignment acknowledgement missing'; end if;
 if (select count(*) from homehelp_private.dispatch_attempts where booking_id=bid)<>2 then raise exception 'allocation audit missing'; end if;
 -- An accepted worker is not released after the response deadline.
 update homehelp_private.dispatch_attempts set created_at=now()-interval '20 minutes' where booking_id=bid and worker_id=w2;
 perform homehelp_private.dispatch();
 if (select worker_id from public.bookings where id=bid) is distinct from w2 then raise exception 'Accepted visit released'; end if;
 -- A new unanswered instant assignment must be offered to a different eligible worker.
 insert into public.bookings(id,customer_id,service_slug,zone_id,mode,starts_at,minutes,address,total_paise,expected_price_paise,request_key)
 values(timeout_bid,c,'sweep-mop',za,'instant',now(),60,'Rollback fixture address',10000,10000,gen_random_uuid());
 perform homehelp_private.dispatch();
 if (select worker_id from public.bookings where id=timeout_bid) is distinct from w1 then raise exception 'Instant first allocation failed'; end if;
 update homehelp_private.dispatch_attempts set created_at=now()-interval '6 minutes' where booking_id=timeout_bid;
 perform homehelp_private.dispatch();
 if (select worker_id from public.bookings where id=timeout_bid) is distinct from w2 then raise exception 'Timeout fallback failed'; end if;
 if not exists(select 1 from public.booking_events where booking_id=timeout_bid and event='assignment_response_timeout') then raise exception 'Timeout event missing'; end if;
 -- Queue rotation: 101 early requests in a locality without supply must not block later bookable work.
 update public.bookings set status='cancelled' where id in (bid,timeout_bid);
 insert into public.service_prices(zone_id,service_slug,minutes,price_paise,enabled) values(zb,'sweep-mop',60,10000,true);
 insert into public.bookings(customer_id,service_slug,zone_id,mode,starts_at,minutes,address,total_paise,expected_price_paise,request_key)
 select c,'sweep-mop',zb,'scheduled',now()+interval '10 minutes',60,'Rollback queue fixture address',10000,10000,gen_random_uuid() from generate_series(1,101);
 insert into public.bookings(id,customer_id,service_slug,zone_id,mode,starts_at,minutes,address,total_paise,expected_price_paise,request_key)
 values(later_bid,c,'sweep-mop',za,'scheduled',now()+interval '2 hours',60,'Rollback queue fixture address',10000,10000,gen_random_uuid());
 perform homehelp_private.dispatch();
 perform homehelp_private.dispatch();
 if (select status from public.bookings where id=later_bid)<>'assigned' then raise exception 'Queue starvation not prevented'; end if;
 perform set_config('request.jwt.claim.sub',c::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);
 perform set_config('homehelp.test_customer_booking',timeout_bid::text,true);
end; $test$;
set local role authenticated;
do $privacy$
begin
 if exists(select 1 from public.booking_events where booking_id=current_setting('homehelp.test_customer_booking')::uuid and event='assignment_response_timeout') then raise exception 'Internal event exposed to customer'; end if;
 if not exists(select 1 from public.booking_events where booking_id=current_setting('homehelp.test_customer_booking')::uuid and event='requested') then raise exception 'Customer timeline unexpectedly hidden'; end if;
 if has_column_privilege('authenticated','public.booking_events','actor','SELECT') then raise exception 'Actor identity exposed'; end if;
end; $privacy$;
reset role;
select 'nearest eligible, wrong skill exclusion, outsider denial, decline fallback, accept idempotence, audit, isolated failure, bounded backoff, unauthorized retry denial, successful recovery, accepted assignment retention, instant timeout reassignment, 102-request queue rotation, customer RLS privacy, mandatory attempt-specific acceptance' as passed;

ROLLBACK;
