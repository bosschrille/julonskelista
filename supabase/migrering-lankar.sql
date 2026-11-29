-- Länkar: vuxna kan ange länk när de lägger till en önskan; föräldrar kan ändra länk i efterhand.
drop function if exists public.jul_add(text, text, text, numeric, text);

create or replace function public.jul_add(p_name text, p_kid text default 'Oklart', p_code text default null,
  p_price numeric default null, p_age text default null, p_url text default null) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare grown boolean := jul.role(p_code) in ('parent','adult'); new_id text; n text := btrim(coalesce(p_name, ''));
  u text := case when grown then nullif(btrim(coalesce(p_url, '')), '') end;
begin
  if n = '' then raise exception 'tomt_namn'; end if;
  if u is not null and (u !~ '^https://[^[:space:]]+$' or length(u) > 500) then raise exception 'fel_lank'; end if;
  if (select count(*) from jul.wishes) >= 300 then raise exception 'listan_full'; end if;
  if not grown and (select count(*) from jul.wishes where source = 'barn') >= 60 then raise exception 'listan_full'; end if;
  insert into jul.wishes(name, kid, price, age, source, url)
  values (left(n, 120),
          case when exists(select 1 from jul.kids k where k.name = p_kid) then p_kid else 'Oklart' end,
          case when grown then p_price end,
          case when grown then left(nullif(btrim(p_age), ''), 20) end,
          case when grown then 'vuxen' else 'barn' end,
          u)
  returning id into new_id;
  return new_id;
end $$;

create or replace function public.jul_update(p_code text, p_id text, p_patch jsonb, p_token text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare r text := jul.role(p_code); w jul.wishes; who text; u text; tok text := nullif(btrim(coalesce(p_token, '')), '');
begin
  if r = 'kid' then raise exception 'fel_kod'; end if;
  if tok is not null and char_length(tok) not between 16 and 64 then tok := null; end if;
  select * into w from jul.wishes where id = p_id for update;
  if not found then raise exception 'finns_inte'; end if;
  who := left(nullif(btrim(p_patch->>'bought_by'), ''), 40);
  if r = 'adult' then
    if not (p_patch ? 'status') or (p_patch - 'status' - 'bought_by') <> '{}'::jsonb then raise exception 'ej_behorig'; end if;
    if tok is null then raise exception 'ingen_enhet'; end if;
    if p_patch->>'status' = 'kopt' then
      if w.status = 'kopt' and w.buyer_token is distinct from tok then raise exception 'redan_kopt'; end if;
      if w.status = 'stryk' then raise exception 'ej_behorig'; end if;
      w.status := 'kopt'; w.bought_by := who; w.buyer_token := tok;
    elsif p_patch->>'status' = 'onskad' then
      if w.status <> 'kopt' or w.buyer_token is distinct from tok then raise exception 'ej_behorig'; end if;
      w.status := 'onskad'; w.bought_by := null; w.buyer_token := null;
    else raise exception 'ej_behorig'; end if;
  else
    if p_patch ? 'status' then
      if p_patch->>'status' not in ('onskad','kanske','kopt','stryk') then raise exception 'fel_status'; end if;
      if p_patch->>'status' = 'kopt' and w.status = 'kopt' and w.bought_by is not null
         and lower(w.bought_by) <> lower(coalesce(who, '')) then
        raise exception 'redan_kopt:%', w.bought_by;
      end if;
      if p_patch->>'status' = 'kopt' then
        w.buyer_token := case when w.status = 'kopt' then coalesce(w.buyer_token, tok) else tok end;
        w.bought_by := who;
      else
        w.buyer_token := null; w.bought_by := null;
      end if;
      w.status := p_patch->>'status';
    end if;
    if p_patch ? 'kid' then
      if not exists(select 1 from jul.kids k where k.name = p_patch->>'kid') then raise exception 'fel_person'; end if;
      w.kid := p_patch->>'kid';
    end if;
    if p_patch ? 'price' then w.price := nullif(p_patch->>'price', '')::numeric; end if;
    if p_patch ? 'url' then
      u := nullif(btrim(coalesce(p_patch->>'url', '')), '');
      if u is not null and (u !~ '^https://[^[:space:]]+$' or length(u) > 500) then raise exception 'fel_lank'; end if;
      if u is distinct from w.url then w.url := u; w.shop := null; end if;
    end if;
  end if;
  update jul.wishes set status = w.status, bought_by = w.bought_by, buyer_token = w.buyer_token, kid = w.kid,
    price = w.price, url = w.url, shop = w.shop, updated_at = now() where id = p_id;
  return jsonb_build_object('id', w.id, 'status', w.status,
    'bought_by', case when r = 'parent' or (w.buyer_token is not null and w.buyer_token = tok) then w.bought_by end,
    'kid', w.kid, 'price', w.price, 'url', w.url, 'shop', w.shop, 'mine', (w.status = 'kopt' and w.buyer_token is not null and w.buyer_token = tok));
end $$;

revoke all on function public.jul_add(text, text, text, numeric, text, text), public.jul_update(text, text, jsonb, text) from public;
grant execute on function public.jul_add(text, text, text, numeric, text, text), public.jul_update(text, text, jsonb, text) to anon, authenticated;
select 'ok' as lankar;
