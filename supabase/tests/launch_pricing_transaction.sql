begin;
do $$begin if (select count(*) from public.zones where not enabled)<>21 then raise exception 'Draft zone count';end if;if (select count(*) from public.service_prices where not enabled)<>504 then raise exception 'Draft tariff count';end if;end$$;
set local role anon;
do $$begin if exists(select 1 from public.zones) or exists(select 1 from public.service_prices) then raise exception 'Draft rates visible';end if;end$$;
reset role;
rollback;
