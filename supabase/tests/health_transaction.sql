begin;
do $$declare a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); v jsonb;blocked boolean:=false;begin
insert into auth.users(id,aud,role,email,raw_app_meta_data) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"super_admin"}'),(c,'authenticated','authenticated',c||'@homehelp.test','{}');
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
v:=public.homehelp_enterprise('health');if v->>'database' is distinct from 'reachable' or v->'dispatch_job' is null or v->'dispatch_job'='null'::jsonb then raise exception 'Scheduler diagnostic failed';end if;
if jsonb_array_length(public.homehelp_enterprise('forecast'))<>7 then raise exception 'Forecast length wrong';end if;
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);execute 'set local role authenticated';
begin perform public.homehelp_enterprise('health');exception when others then blocked:=true;end;if not blocked then raise exception 'Customer accessed diagnostic';end if;execute 'reset role';end;$$;
rollback;
