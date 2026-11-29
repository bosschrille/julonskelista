-- Roller (förälder/släkt/barn), bilder och barn som går att ändra i inställningar.
-- Koderna sätts separat och ligger aldrig i repot.

-- 1) Bilder
create table if not exists jul.images(
  wish_id text primary key references jul.wishes(id) on delete cascade,
  data text not null check (data ~ '^data:image/(jpeg|webp|png);base64,' and length(data) <= 350000),
  updated_at timestamptz not null default now()
);
alter table jul.images enable row level security;

-- 2) Barn
create table if not exists jul.kids(
  name text primary key check (char_length(name) between 1 and 30),
  age int check (age is null or age between 0 and 25),
  sort_order int not null default 50,
  special boolean not null default false
);
alter table jul.kids enable row level security;
insert into jul.kids(name, age, sort_order, special) values
  ('Theodor', 8, 1, false), ('Thilde', 6, 2, false), ('Båda', null, 90, true), ('Oklart', null, 99, true)
on conflict (name) do nothing;
alter table jul.wishes drop constraint if exists wishes_kid_check;
alter table jul.wishes drop constraint if exists wishes_kid_fkey;
alter table jul.wishes add constraint wishes_kid_fkey foreign key (kid) references jul.kids(name)
  on update cascade on delete set default;

-- 3) Roller
alter table jul.config add column if not exists parent_salt text;
alter table jul.config add column if not exists parent_hash text;
alter table jul.config add column if not exists family_code text;
alter table jul.wishes add column if not exists buyer_token text;
alter table jul.wishes drop constraint if exists wishes_buyer_token_check;
alter table jul.wishes add constraint wishes_buyer_token_check
  check (buyer_token is null or char_length(buyer_token) between 16 and 64);

create or replace function jul.role(p_code text) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when p_code is null or btrim(p_code) = '' then 'kid'
    when exists(select 1 from jul.config c where c.parent_hash is not null
                and c.parent_hash = encode(extensions.digest(c.parent_salt || upper(btrim(p_code)), 'sha256'), 'hex')) then 'parent'
    when jul.is_adult(p_code) then 'adult'
    else 'kid' end;
$$;
create or replace function jul.kids_json() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', name, 'age', age, 'special', special) order by sort_order, name), '[]'::jsonb)
  from jul.kids;
$$;
revoke all on function jul.role(text), jul.kids_json() from public, anon, authenticated;

drop function if exists public.jul_check(text);
drop function if exists public.jul_list(text);
drop function if exists public.jul_update(text, text, jsonb);

create or replace function public.jul_list(p_code text default null, p_token text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r text := jul.role(p_code); tok text := nullif(btrim(coalesce(p_token, '')), '');
begin
  if r = 'parent' then
    return jsonb_build_object('role', 'parent', 'adult', true, 'kids', jul.kids_json(),
      'family_code', (select c.family_code from jul.config c where c.id = 1),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'name',w.name,'kid',w.kid,'price',w.price,'age',w.age,
        'note',w.note,'deal',w.deal,'url',w.url,'shop',w.shop,'status',w.status,'bought_by',w.bought_by,'source',w.source,
        'order',w.sort_order,'mine',(w.status = 'kopt' and tok is not null and w.buyer_token = tok),
        'img',(extract(epoch from i.updated_at) * 1000)::bigint) order by w.sort_order)
        from jul.wishes w left join jul.images i on i.wish_id = w.id), '[]'::jsonb));
  elsif r = 'adult' then
    -- Släkt: köpta saker syns inte, utom de man köpt själv. Aldrig vem som köpt.
    return jsonb_build_object('role', 'adult', 'adult', true, 'kids', jul.kids_json(),
      'socks', (select coalesce(jsonb_object_agg(x.kid, jsonb_build_object('n', x.n, 'k', x.k)), '{}'::jsonb) from (
        select kid, count(*) filter (where status <> 'stryk') n, count(*) filter (where status = 'kopt') k
        from jul.wishes group by kid) x),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'name',w.name,'kid',w.kid,'price',w.price,'age',w.age,
        'note',w.note,'deal',w.deal,'url',w.url,'shop',w.shop,
        'status', case when w.status = 'kopt' then 'kopt' else 'onskad' end,
        'bought_by', case when w.status = 'kopt' then w.bought_by end, 'mine', w.status = 'kopt',
        'source',w.source,'order',w.sort_order,'img',(extract(epoch from i.updated_at) * 1000)::bigint) order by w.sort_order)
        from jul.wishes w left join jul.images i on i.wish_id = w.id
        where w.status in ('onskad','kanske') or (w.status = 'kopt' and tok is not null and w.buyer_token = tok)), '[]'::jsonb));
  end if;
  -- Barn: inga priser, ingen status, inget om vem som köpt
  return jsonb_build_object('role', 'kid', 'adult', false, 'kids', jul.kids_json(), 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id',w.id,'name',w.name,'kid',w.kid,'age',w.age,'source',w.source,'order',w.sort_order,
      'img',(extract(epoch from i.updated_at) * 1000)::bigint) order by w.sort_order)
    from jul.wishes w left join jul.images i on i.wish_id = w.id where w.status <> 'stryk'), '[]'::jsonb));
end $$;

create or replace function public.jul_add(p_name text, p_kid text default 'Oklart', p_code text default null,
  p_price numeric default null, p_age text default null) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare grown boolean := jul.role(p_code) in ('parent','adult'); new_id text; n text := btrim(coalesce(p_name, ''));
begin
  if n = '' then raise exception 'tomt_namn'; end if;
  if (select count(*) from jul.wishes) >= 300 then raise exception 'listan_full'; end if;
  if not grown and (select count(*) from jul.wishes where source = 'barn') >= 60 then raise exception 'listan_full'; end if;
  insert into jul.wishes(name, kid, price, age, source)
  values (left(n, 120),
          case when exists(select 1 from jul.kids k where k.name = p_kid) then p_kid else 'Oklart' end,
          case when grown then p_price end,
          case when grown then left(nullif(btrim(p_age), ''), 20) end,
          case when grown then 'vuxen' else 'barn' end)
  returning id into new_id;
  return new_id;
end $$;

create or replace function public.jul_update(p_code text, p_id text, p_patch jsonb, p_token text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare r text := jul.role(p_code); w jul.wishes; who text; tok text := nullif(btrim(coalesce(p_token, '')), '');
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
  end if;
  update jul.wishes set status = w.status, bought_by = w.bought_by, buyer_token = w.buyer_token, kid = w.kid,
    price = w.price, updated_at = now() where id = p_id;
  return jsonb_build_object('id', w.id, 'status', w.status,
    'bought_by', case when r = 'parent' or (w.buyer_token is not null and w.buyer_token = tok) then w.bought_by end,
    'kid', w.kid, 'price', w.price, 'mine', (w.status = 'kopt' and w.buyer_token is not null and w.buyer_token = tok));
end $$;

create or replace function public.jul_delete(p_code text, p_id text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if jul.role(p_code) <> 'parent' then raise exception 'ej_behorig'; end if;
  delete from jul.wishes where id = p_id;
end $$;

create or replace function public.jul_image(p_id text) returns text
language sql stable security definer set search_path = '' as $$
  select i.data from jul.images i where i.wish_id = p_id;
$$;

create or replace function public.jul_set_image(p_code text, p_id text, p_data text) returns bigint
language plpgsql volatile security definer set search_path = '' as $$
declare r text := jul.role(p_code); ts timestamptz;
begin
  if r = 'kid' then raise exception 'fel_kod'; end if;
  if not exists(select 1 from jul.wishes where id = p_id) then raise exception 'finns_inte'; end if;
  -- Släkt får bara lägga till en bild där det saknas (t.ex. på en ny önskan), inte byta/ta bort.
  if r = 'adult' and (coalesce(p_data, '') = '' or exists(select 1 from jul.images where wish_id = p_id)) then
    raise exception 'ej_behorig';
  end if;
  if coalesce(p_data, '') = '' then delete from jul.images where wish_id = p_id; return null; end if;
  if p_data !~ '^data:image/(jpeg|webp|png);base64,' or length(p_data) > 350000 then raise exception 'fel_bild'; end if;
  insert into jul.images(wish_id, data, updated_at) values (p_id, p_data, now())
  on conflict (wish_id) do update set data = excluded.data, updated_at = excluded.updated_at
  returning updated_at into ts;
  return (extract(epoch from ts) * 1000)::bigint;
end $$;

create or replace function public.jul_kid_save(p_code text, p_old text, p_name text, p_age int default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare n text := btrim(coalesce(p_name, ''));
begin
  if jul.role(p_code) <> 'parent' then raise exception 'ej_behorig'; end if;
  if char_length(n) not between 1 and 30 or lower(n) in ('båda','oklart','alla') then raise exception 'fel_namn'; end if;
  if p_age is not null and p_age not between 0 and 25 then raise exception 'fel_alder'; end if;
  if coalesce(p_old, '') = '' then
    if (select count(*) from jul.kids where not special) >= 8 then raise exception 'for_manga'; end if;
    if exists(select 1 from jul.kids where lower(name) = lower(n)) then raise exception 'finns_redan'; end if;
    insert into jul.kids(name, age, sort_order)
    values (n, p_age, coalesce((select max(sort_order) from jul.kids where not special), 0) + 1);
  else
    if not exists(select 1 from jul.kids where name = p_old and not special) then raise exception 'finns_inte'; end if;
    if lower(n) <> lower(p_old) and exists(select 1 from jul.kids where lower(name) = lower(n)) then raise exception 'finns_redan'; end if;
    update jul.kids set name = n, age = p_age where name = p_old;
  end if;
  return jul.kids_json();
end $$;

create or replace function public.jul_kid_delete(p_code text, p_name text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  if jul.role(p_code) <> 'parent' then raise exception 'ej_behorig'; end if;
  delete from jul.kids where name = p_name and not special;  -- önskningarna flyttas till 'Oklart'
  if not found then raise exception 'finns_inte'; end if;
  return jul.kids_json();
end $$;

revoke all on function public.jul_list(text, text), public.jul_add(text, text, text, numeric, text),
  public.jul_update(text, text, jsonb, text), public.jul_delete(text, text), public.jul_image(text),
  public.jul_set_image(text, text, text), public.jul_kid_save(text, text, text, int),
  public.jul_kid_delete(text, text) from public;
grant execute on function public.jul_list(text, text), public.jul_add(text, text, text, numeric, text),
  public.jul_update(text, text, jsonb, text), public.jul_delete(text, text), public.jul_image(text),
  public.jul_set_image(text, text, text), public.jul_kid_save(text, text, text, int),
  public.jul_kid_delete(text, text) to anon, authenticated;

select name, age from jul.kids order by sort_order;
