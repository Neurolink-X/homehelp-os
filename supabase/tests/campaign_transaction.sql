begin;
do $$declare a uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); v_inviter uuid:=gen_random_uuid(); z uuid; code text; bookid uuid; v jsonb;denied boolean:=false;begin
insert into auth.users(id,aud,role,email,raw_app_meta_data,email_confirmed_at) values(a,'authenticated','authenticated',a||'@homehelp.test','{"role":"super_admin"}',now()),(c,'authenticated','authenticated',c||'@homehelp.test','{}',now()),(v_inviter,'authenticated','authenticated',v_inviter||'@homehelp.test','{}',now());
insert into public.zones(city,pincode,enabled) values('Coupon QA','999997',true) returning id into z;
perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_set_tariff(z,'hourly-help',60,15000,true);
perform public.homehelp_enterprise('save_campaign',jsonb_build_object('code','QA25','kind','coupon','amount_paise',2500,'starts_at',now()-interval '1 day','ends_at',now()+interval '1 day','enabled',true));
perform public.homehelp_enterprise('save_campaign',jsonb_build_object('code','QAREF','kind','referral','amount_paise',1000,'starts_at',now()-interval '1 day','ends_at',now()+interval '1 day','enabled',true));
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',v_inviter,'role','authenticated')::text,true);execute 'set local role authenticated';
code:=public.homehelp_enterprise('referral_summary')->>'code';
execute 'reset role';perform set_config('request.jwt.claims',jsonb_build_object('sub',c,'role','authenticated')::text,true);execute 'set local role authenticated';
perform public.homehelp_enterprise('claim_referral',jsonb_build_object('code',code));
v:=public.homehelp_enterprise('coupon_quote','{"code":"QA25"}');if (v->>'discount_paise')::int<>2500 then raise exception 'Coupon quote failed';end if;
insert into public.bookings(service_slug,zone_id,mode,starts_at,minutes,address,request_key,expected_price_paise,coupon_code) values('hourly-help',z,'scheduled',now()+interval '1 hour',60,'Fictional coupon address',gen_random_uuid(),12500,'QA25') returning id into bookid;
begin perform public.homehelp_enterprise('coupon_quote','{"code":"QA25"}');exception when others then denied:=true;end;if not denied then raise exception 'Coupon reuse allowed';end if;
execute 'reset role';
if not exists(select 1 from homehelp_private.referral_attributions where invitee=c and referral_attributions.inviter=v_inviter) then raise exception 'Referral claim failed';end if;
end;$$;
rollback;
