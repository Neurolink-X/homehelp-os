begin;
do $$declare a uuid:=gen_random_uuid();c uuid:=gen_random_uuid();v jsonb;blocked boolean:=false;d date:=(now() at time zone 'Asia/Kolkata')::date;begin
insert into auth.users(id,aud,role,email,raw_app_meta_data) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"super_admin"}'),(c,'authenticated','authenticated',c||'@homehelp.test','{}');
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_enterprise('expense',jsonb_build_object('category','operations','amount_paise',1234,'description','QA expense','date',d));
v:=public.homehelp_enterprise('finance_report',jsonb_build_object('from',d,'to',d));
if jsonb_array_length(v)<>1 or (v->0->>'expenses')::int<>1234 or (v->0->>'contribution')::int<>-1234 then raise exception 'Financial report failed: %',v;end if;
blocked:=false;begin perform public.homehelp_enterprise('finance_report',jsonb_build_object('from',d-366,'to',d));exception when others then blocked:=true;end;
if not blocked then raise exception 'Invalid range accepted';end if;
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);execute 'set local role authenticated';blocked:=false;begin perform public.homehelp_enterprise('finance_report',jsonb_build_object('from',d,'to',d));exception when others then blocked:=true;end;
if not blocked then raise exception 'Unauthorized finance report';end if;execute 'reset role';end;$$;
rollback;
