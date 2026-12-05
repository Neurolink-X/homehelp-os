-- Run after both partner migrations on a test database; all fixtures rolled back.
begin;
do $$
declare a uuid:=gen_random_uuid(); w uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); z uuid; invite uuid; app uuid; incident uuid:=gen_random_uuid(); st timestamptz:=now()+interval '3 hours'; denied boolean;
begin
 insert into auth.users(id,aud,role,email,email_confirmed_at,raw_app_meta_data) values
 (a,'authenticated','authenticated',a||'@homehelp.test',now(),'{"role":"admin"}'),
 (w,'authenticated','authenticated',w||'@homehelp.test',now(),'{}'),
 (outsider,'authenticated','authenticated',outsider||'@homehelp.test',now(),'{}');
 insert into public.zones(city,pincode,enabled) values('Workforce QA','999995',false) returning id into z;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
 invite:=(public.homehelp_recruitment('create',jsonb_build_object('name','QA Worker','email',w||'@homehelp.test','city','QA'))->>'id')::uuid;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',outsider,'role','authenticated')::text,true);
 denied:=false;
 begin perform public.homehelp_recruitment('submit',jsonb_build_object('invite',invite,'full_name','Wrong worker','phone','9876543210','city','QA','skills','Cleaning'));exception when others then denied:=true;end;
 if not denied then raise exception 'Wrong account claimed invite';end if;
 denied:=false;
 begin perform public.homehelp_workforce('directory','{}');exception when others then denied:=true;end;
 if not denied then raise exception 'Directory exposed';end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
 app:=(public.homehelp_recruitment('submit',jsonb_build_object('invite',invite,'full_name','QA Worker','phone','9876543210','city','QA','skills','Cleaning'))->>'id')::uuid;
 if app is null then raise exception 'Application missing';end if;
 perform public.homehelp_workforce('report_safety',jsonb_build_object('request_id',incident,'kind','harassment','description','Fictional QA incident'));
 perform public.homehelp_workforce('report_safety',jsonb_build_object('request_id',incident,'kind','harassment','description','Fictional QA incident'));
 if jsonb_array_length(public.homehelp_workforce('my_incidents','{}'))<>1 then raise exception 'Safety retry duplicated report';end if;
 denied:=false;
 begin perform public.homehelp_workforce('plan_shift',jsonb_build_object('worker_id',w,'zone_id',z,'from',st,'until',st+interval '4 hours'));exception when others then denied:=true;end;
 if not denied then raise exception 'Unauthorized shift';end if;
 execute 'reset role';
 update public.worker_applications set status='approved',kyc_verified=true,training_verified=true,training_passed_at=now(),verified_skills=array['hourly-help'] where id=app;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
 perform public.homehelp_workforce('plan_shift',jsonb_build_object('worker_id',w,'zone_id',z,'from',st,'until',st+interval '4 hours'));
 denied:=false;
 begin perform public.homehelp_workforce('plan_shift',jsonb_build_object('worker_id',w,'zone_id',z,'from',st+interval '1 hour','until',st+interval '5 hours'));exception when others then denied:=true;end;
 if not denied then raise exception 'Overlapping planned shift';end if;
 execute 'reset role';
 if (select enabled from public.zones where id=z) then raise exception 'Prelaunch activated coverage';end if;
 if not exists(select 1 from public.professional_slots where worker_id=w and zone_id=z) then raise exception 'Prelaunch shift missing';end if;
end;$$;
rollback;
