-- Låter funktionen lank-info kolla att anroparen har vuxen- eller föräldrakod.
create or replace function public.jul_role(p_code text) returns text
language sql stable security definer set search_path = '' as $$ select jul.role(p_code); $$;
revoke all on function public.jul_role(text) from public;
grant execute on function public.jul_role(text) to anon, authenticated;
select public.jul_role(null) as utan_kod;
