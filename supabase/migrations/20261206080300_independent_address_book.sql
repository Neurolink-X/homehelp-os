begin;
-- Address ownership is independent of the currently enabled service network.
alter table public.customer_addresses alter column zone_id drop not null;
alter table public.customer_addresses add column if not exists city text;
alter table public.customer_addresses add column if not exists pincode text;
update public.customer_addresses a set city=z.city,pincode=z.pincode from public.zones z where a.zone_id=z.id and (a.city is null or a.pincode is null);
alter table public.customer_addresses add constraint customer_address_location_check check (
 (city is not null and length(trim(city)) between 2 and 100 and pincode is not null and pincode ~ '^[1-9][0-9]{5}$') or (city is null and pincode is null and zone_id is not null)
);
-- Canonicalize legacy writes when an old client supplies a zone, not a PIN.
create or replace function homehelp_private.address_location_from_zone() returns trigger language plpgsql set search_path='' as $$
begin
 if new.zone_id is not null then
 select z.city,z.pincode into new.city,new.pincode from public.zones z where z.id=new.zone_id;
 end if;
 return new;
end $$;
drop trigger if exists customer_address_location_from_zone on public.customer_addresses;
create trigger customer_address_location_from_zone before insert or update of zone_id on public.customer_addresses for each row execute function homehelp_private.address_location_from_zone();
revoke all on function homehelp_private.address_location_from_zone() from public,anon,authenticated;
-- Keep legacy clients compatible while allowing future unmatched PINs.
create or replace function homehelp_private.save_customer_address(p_id uuid,p_label text,p_address text,p_city text,p_pin text,p_default boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare owner_id uuid:=auth.uid(); target uuid:=coalesce(p_id,gen_random_uuid()); area public.zones%rowtype; town text;
begin
 if owner_id is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,false) then raise exception 'Authentication required' using errcode='42501';end if;
 if coalesce(length(trim(p_label)),0) not between 1 and 40 or coalesce(length(trim(p_address)),0) not between 10 and 500 or coalesce(length(trim(p_city)),0) not between 2 and 100 or coalesce(p_pin,'') !~ '^[1-9][0-9]{5}$' then raise exception 'Enter valid address details' using errcode='22023';end if;
 select * into area from public.zones where pincode=p_pin;
 town:=coalesce(area.city,trim(p_city));
 insert into public.customer_addresses(id,user_id,label,address,city,pincode,zone_id) values(target,owner_id,trim(p_label),trim(p_address),town,p_pin,area.id)
 on conflict(id) do update set label=excluded.label,address=excluded.address,city=excluded.city,pincode=excluded.pincode,zone_id=excluded.zone_id
 where customer_addresses.user_id=owner_id;
 if not found then raise exception 'Address not found' using errcode='42501';end if;
 if p_default then
 insert into public.customer_preferences(user_id,default_address_id,preferred_mode,preferred_minutes) values(owner_id,target,'instant',60)
 on conflict(user_id) do update set default_address_id=excluded.default_address_id;
 end if;
 return jsonb_build_object('id',target,'city',town,'pincode',p_pin,'zone_id',area.id,'enabled',coalesce(area.enabled,false));
end $$;
revoke all on function homehelp_private.save_customer_address(uuid,text,text,text,text,boolean) from public,anon;
grant execute on function homehelp_private.save_customer_address(uuid,text,text,text,text,boolean) to authenticated;
create or replace function public.homehelp_save_address(p_id uuid,p_label text,p_address text,p_city text,p_pin text,p_default boolean)
returns jsonb language sql security invoker set search_path='' as $$ select homehelp_private.save_customer_address(p_id,p_label,p_address,p_city,p_pin,p_default) $$;
revoke all on function public.homehelp_save_address(uuid,text,text,text,text,boolean) from public,anon;
grant execute on function public.homehelp_save_address(uuid,text,text,text,text,boolean) to authenticated;
commit;
