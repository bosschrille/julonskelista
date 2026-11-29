-- Byt namn: Teodor -> Theodor, Tilde -> Thilde
alter table jul.wishes drop constraint if exists wishes_kid_check;
update jul.wishes set kid = case kid when 'Teodor' then 'Theodor' when 'Tilde' then 'Thilde' else kid end,
  name = replace(replace(name,'Teodor','Theodor'),'Tilde','Thilde'),
  note = replace(replace(note,'Teodor','Theodor'),'Tilde','Thilde'),
  deal = replace(replace(deal,'Teodor','Theodor'),'Tilde','Thilde'),
  shop = replace(replace(shop,'Teodor','Theodor'),'Tilde','Thilde');
alter table jul.wishes alter column kid set default 'Oklart';
alter table jul.wishes add constraint wishes_kid_check check (kid in ('Theodor','Thilde','Båda','Oklart'));

-- Julönskelistan: schema. Tabellerna ligger i schemat "jul" som INTE exponeras via API:t.
-- All åtkomst går via funktionerna public.jul_* nedan. Familjekoden lagras bara som saltad hash.
create extension if not exists pgcrypto with schema extensions;

create schema if not exists jul;
revoke all on schema jul from public, anon, authenticated;

create table if not exists jul.config(
  id int primary key default 1 check (id = 1),
  salt text not null,
  code_hash text not null
);
alter table jul.config enable row level security;

create table if not exists jul.wishes(
  id text primary key default ('w' || substr(md5(random()::text || clock_timestamp()::text), 1, 12)),
  name text not null check (char_length(name) between 1 and 120),
  kid text not null default 'Oklart' check (kid in ('Theodor','Thilde','Båda','Oklart')),
  price numeric check (price is null or (price >= 0 and price < 100000)),
  age text check (char_length(age) <= 20),
  note text check (char_length(note) <= 500),
  deal text check (char_length(deal) <= 500),
  url text check (url is null or url ~ '^https://'),
  shop text check (char_length(shop) <= 60),
  status text not null default 'onskad' check (status in ('onskad','kanske','kopt','stryk')),
  bought_by text check (char_length(bought_by) <= 40),
  source text not null default 'vuxen' check (source in ('vuxen','barn')),
  sort_order double precision not null default extract(epoch from clock_timestamp()),
  updated_at timestamptz not null default now()
);
alter table jul.wishes enable row level security;

create or replace function jul.is_adult(p_code text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(p_code is not null and exists(
    select 1 from jul.config c
    where c.code_hash = encode(extensions.digest(c.salt || upper(trim(p_code)), 'sha256'), 'hex')), false);
$$;
revoke all on function jul.is_adult(text) from public, anon, authenticated;

create or replace function public.jul_check(p_code text) returns boolean
language sql stable security definer set search_path = '' as $$ select jul.is_adult(p_code); $$;

create or replace function public.jul_list(p_code text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare adult boolean := jul.is_adult(p_code);
begin
  if adult then
    return jsonb_build_object('adult', true, 'items', coalesce((
      select jsonb_agg(jsonb_build_object('id',id,'name',name,'kid',kid,'price',price,'age',age,'note',note,
        'deal',deal,'url',url,'shop',shop,'status',status,'bought_by',bought_by,'source',source,'order',sort_order)
        order by sort_order) from jul.wishes), '[]'::jsonb));
  end if;
  -- Barnvy: inga priser, ingen status, inget om vem som köpt
  return jsonb_build_object('adult', false, 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id',id,'name',name,'kid',kid,'age',age,'source',source,'order',sort_order)
      order by sort_order) from jul.wishes where status <> 'stryk'), '[]'::jsonb));
end $$;

create or replace function public.jul_add(p_name text, p_kid text default 'Oklart', p_code text default null,
  p_price numeric default null, p_age text default null) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare adult boolean := jul.is_adult(p_code); new_id text; n text := btrim(coalesce(p_name, ''));
begin
  if n = '' then raise exception 'tomt_namn'; end if;
  if (select count(*) from jul.wishes) >= 200 then raise exception 'listan_full'; end if;
  if not adult and (select count(*) from jul.wishes where source = 'barn') >= 60 then raise exception 'listan_full'; end if;
  insert into jul.wishes(name, kid, price, age, source)
  values (left(n, 120),
          case when p_kid in ('Theodor','Thilde','Båda','Oklart') then p_kid else 'Oklart' end,
          case when adult then p_price end,
          case when adult then left(nullif(btrim(p_age), ''), 20) end,
          case when adult then 'vuxen' else 'barn' end)
  returning id into new_id;
  return new_id;
end $$;

create or replace function public.jul_update(p_code text, p_id text, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare w jul.wishes; who text;
begin
  if not jul.is_adult(p_code) then raise exception 'fel_kod'; end if;
  select * into w from jul.wishes where id = p_id for update;
  if not found then raise exception 'finns_inte'; end if;
  if p_patch ? 'status' then
    if p_patch->>'status' not in ('onskad','kanske','kopt','stryk') then raise exception 'fel_status'; end if;
    who := left(nullif(btrim(p_patch->>'bought_by'), ''), 40);
    if p_patch->>'status' = 'kopt' and w.status = 'kopt' and w.bought_by is not null
       and lower(w.bought_by) <> lower(coalesce(who, '')) then
      raise exception 'redan_kopt:%', w.bought_by;
    end if;
    w.status := p_patch->>'status';
    w.bought_by := case when w.status = 'kopt' then who else null end;
  end if;
  if p_patch ? 'kid' then
    if p_patch->>'kid' not in ('Theodor','Thilde','Båda','Oklart') then raise exception 'fel_person'; end if;
    w.kid := p_patch->>'kid';
  end if;
  if p_patch ? 'price' then w.price := nullif(p_patch->>'price', '')::numeric; end if;
  update jul.wishes set status = w.status, bought_by = w.bought_by, kid = w.kid, price = w.price, updated_at = now()
   where id = p_id;
  return jsonb_build_object('id', w.id, 'status', w.status, 'bought_by', w.bought_by, 'kid', w.kid, 'price', w.price);
end $$;

create or replace function public.jul_delete(p_code text, p_id text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not jul.is_adult(p_code) then raise exception 'fel_kod'; end if;
  delete from jul.wishes where id = p_id;
end $$;

revoke all on function public.jul_check(text), public.jul_list(text),
  public.jul_add(text, text, text, numeric, text), public.jul_update(text, text, jsonb),
  public.jul_delete(text, text) from public;
grant execute on function public.jul_check(text), public.jul_list(text),
  public.jul_add(text, text, text, numeric, text), public.jul_update(text, text, jsonb),
  public.jul_delete(text, text) to anon, authenticated;

select kid, count(*) from jul.wishes group by kid order by kid;
