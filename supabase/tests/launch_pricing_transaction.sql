begin;
do $$begin
if (select count(*) from public.zones where not enabled)<>784 then raise exception 'Draft zone count';end if;
if (select count(*) from public.service_prices where not enabled)<>18816 then raise exception 'Draft tariff count';end if;
if exists(select 1 from public.zones z left join public.service_prices s on s.zone_id=z.id group by z.id having count(s.zone_id)<>24) then raise exception 'Missing locality tariffs';end if;
end$$;
set local role anon;
do $$begin if exists(select 1 from public.zones) or exists(select 1 from public.service_prices) then raise exception 'Draft rates visible';end if;end$$;
reset role;
rollback;
