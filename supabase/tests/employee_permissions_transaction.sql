begin;
do $$declare a uuid:=gen_random_uuid();c uuid:=gen_random_uuid();v jsonb;blocked boolean:=false;begin
insert into auth.users(id,aud,role,email,raw_app_meta_data,email_confirmed_at) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"super_admin"}',now()),(c,'authenticated','authenticated',c||'@homehelp.test','{}',now());
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_enterprise('set_employee',jsonb_build_object('id',c,'scopes',jsonb_build_array('crm','finance_read')));
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);execute 'set local role authenticated';
v:=public.homehelp_enterprise('my_permissions');if not v @> '["crm","finance_read"]'::jsonb then raise exception 'Permission lookup failed';end if;
perform public.homehelp_enterprise('customers');perform public.homehelp_enterprise('finance');
begin perform public.homehelp_enterprise('expense','{"category":"operations","amount_paise":100,"description":"Unauthorized"}');exception when others then blocked:=true;end;
if not blocked then raise exception 'Read-only employee wrote expense';end if;
blocked:=false;begin perform public.homehelp_enterprise('incidents');exception when others then blocked:=true;end;if not blocked then raise exception 'Unauthorized incident access';end if;
blocked:=false;begin perform public.homehelp_operation('set_zone',null,null,'{"city":"QA","pincode":"999994","enabled":true}');exception when others then blocked:=true;end;if not blocked then raise exception 'Legacy operation bypass';end if;
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';perform public.homehelp_enterprise('set_role',jsonb_build_object('id',c,'role','customer'));execute 'reset role';
perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated','app_metadata',jsonb_build_object('role','employee'))::text,true);execute 'set local role authenticated';blocked:=false;begin perform public.homehelp_enterprise('finance');exception when others then blocked:=true;end;if not blocked then raise exception 'Stale role granted access';end if;execute 'reset role';end;$$;
rollback;
