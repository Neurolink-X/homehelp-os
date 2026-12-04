begin;
do $$declare a uuid:=gen_random_uuid();w uuid:=gen_random_uuid();z uuid; sid uuid;blocked boolean:=false;st timestamptz:=now()+interval '3 hours';begin
insert into auth.users(id,aud,role,email,raw_app_meta_data) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"admin"}'),(w,'authenticated','authenticated',w||'@homehelp.test','{}');
insert into public.zones(city,pincode,enabled) values('Shift QA','999996',true) returning id into z;
insert into public.worker_applications(user_id,full_name,phone,city,skills,status,kyc_verified,training_verified,training_passed_at,verified_skills) values(w,'QA worker','9999999999','QA','Help','approved',true,true,now(),array['hourly-help']);
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_enterprise('schedule_worker',jsonb_build_object('id',w,'zone_id',z,'from',st,'until',st+interval '2 hours'));
begin perform public.homehelp_enterprise('schedule_worker',jsonb_build_object('id',w,'zone_id',z,'from',st+interval '1 hour','until',st+interval '3 hours'));exception when others then blocked:=true;end;
if not blocked then raise exception 'Overlapping admin shifts accepted';end if;
sid:=(public.homehelp_enterprise('worker_slots',jsonb_build_object('id',w))->0->>'id')::uuid;
if sid is null then raise exception 'Shift missing';end if;
perform public.homehelp_enterprise('remove_worker_slot',jsonb_build_object('id',sid));
if jsonb_array_length(public.homehelp_enterprise('worker_slots',jsonb_build_object('id',w)))<>0 then raise exception 'Shift not removed';end if;
execute 'reset role';end;$$;
rollback;
