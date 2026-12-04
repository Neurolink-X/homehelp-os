begin;
do $$declare a uuid:=gen_random_uuid();c uuid:=gen_random_uuid();z uuid;blocked boolean:=false;begin
insert into auth.users(id,aud,role,email,raw_app_meta_data) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"super_admin"}'),(c,'authenticated','authenticated',c||'@homehelp.test','{}');
insert into public.zones(city,pincode,enabled) values('Catalogue QA','999995',true) returning id into z;
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_enterprise('save_service','{"slug":"custom-test","name":"QA custom service","category":"Other","description":"QA standalone service","image_slug":"bathroom","active":true}');
perform public.homehelp_set_tariff(z,'custom-test',60,10000,true);
begin perform public.homehelp_enterprise('save_service','{"slug":"custom-bad","name":"QA bad","category":"Other","description":"Invalid photo","image_path":"00000000-0000-0000-0000-000000000001.webp","active":true}');exception when others then blocked:=true;end;
if not blocked then raise exception 'Missing photo accepted';end if;
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);execute 'set local role authenticated';
insert into public.bookings(service_slug,zone_id,mode,starts_at,minutes,address,request_key,expected_price_paise) values('custom-test',z,'scheduled',now()+interval '2 hours',60,'Fictional QA address',gen_random_uuid(),10000);
blocked:=false;begin perform public.homehelp_enterprise('save_service','{"slug":"custom-test","name":"Tampered name","category":"Other","active":true}');exception when others then blocked:=true;end;if not blocked then raise exception 'Customer service write accepted';end if;
execute 'reset role';end;$$;
rollback;
