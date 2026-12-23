-- MEDLAB : pack ouvert + R1 / R2.
-- Collez tout ce bloc dans Supabase -> SQL Editor, puis cliquez sur Run.
-- Vous pouvez le relancer sans risque : tout est en "if not exists" ou
-- "create or replace".

-- 1) Colonnes manquantes sur les articles.
alter table public.items add column if not exists photo     text;
alter table public.items add column if not exists r1        numeric not null default 0;
alter table public.items add column if not exists r2        numeric not null default 0;
alter table public.items add column if not exists r1_box    numeric not null default 0;
alter table public.items add column if not exists r2_box    numeric not null default 0;
alter table public.items add column if not exists opened_at date;
alter table public.items add column if not exists open_qty  numeric not null default 0;
alter table public.items add column if not exists stab_days int not null default 0;
alter table public.items add column if not exists qc_lot    text;
alter table public.items add column if not exists qc_date   date;

grant update (photo, r1, r2, r1_box, r2_box,
              opened_at, open_qty, stab_days, qc_lot, qc_date)
  on public.items to authenticated;

-- 2) R1 / R2 : utiliser un R1, un R2, ou ouvrir une boite fermee.
drop function if exists public.use_reagent(uuid, text);
create or replace function public.use_reagent(_item uuid, _part text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  _it  public.items%rowtype;
  _uid uuid := auth.uid();
  _by  text;
  _nm  text;
  _q numeric;
  _r1 numeric;
  _r2 numeric;
begin
  if _part not in ('r1', 'r2', 'box') then raise exception 'Choix invalide'; end if;
  select * into _it from public.items where id = _item for update;
  if not found then raise exception 'Article introuvable'; end if;
  select name into _by from public.members where user_id = _uid and lab_id = _it.lab_id;
  if _by is null or not public.has_perm(_it.lab_id, 'move') then raise exception 'Permission refusee'; end if;

  if _part = 'box' then
    if _it.qty < 1 then raise exception 'Aucune boite fermee'; end if;
    update public.items set qty = qty - 1, r1 = r1 + _it.r1_box, r2 = r2 + _it.r2_box,
           opened_at = coalesce(opened_at, current_date)
     where id = _item returning qty, r1, r2 into _q, _r1, _r2;
    _nm := _it.name || ' - boite ouverte';
  elsif _part = 'r1' then
    if _it.r1 < 1 then raise exception 'Plus de R1 : ouvrez une boite'; end if;
    update public.items set r1 = r1 - 1 where id = _item returning qty, r1, r2 into _q, _r1, _r2;
    _nm := _it.name || ' - R1';
  else
    if _it.r2 < 1 then raise exception 'Plus de R2 : ouvrez une boite'; end if;
    update public.items set r2 = r2 - 1 where id = _item returning qty, r1, r2 into _q, _r1, _r2;
    _nm := _it.name || ' - R2';
  end if;

  insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
  values (_it.lab_id, _item, left(_nm, 200), 'out', 1, _uid, _by);

  return jsonb_build_object('qty', _q, 'r1', _r1, 'r2', _r2);
end $$;

-- 3) Ouvrir un pack : la quantite scellee baisse de 1, le contenu passe dans le
-- pack ouvert, et un mouvement de sortie est ecrit dans le journal.
drop function if exists public.open_pack(uuid, numeric);
create or replace function public.open_pack(_item uuid, _qty numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  _it public.items%rowtype;
  _uid uuid := auth.uid();
  _by text;
  _q numeric;
  _o numeric;
  _d date;
  _p numeric;
  _mv uuid;
begin
  if _qty is null or _qty <= 0 then raise exception 'Quantite invalide'; end if;
  select * into _it from public.items where id = _item for update;
  if not found then raise exception 'Article introuvable'; end if;
  select name into _by from public.members where user_id = _uid and lab_id = _it.lab_id;
  if _by is null or not public.has_perm(_it.lab_id, 'move') then raise exception 'Permission refusee'; end if;
  if _it.qty < 1 then raise exception 'Aucun pack ferme'; end if;

  update public.items set qty = qty - 1, open_qty = open_qty + _qty,
         opened_at = coalesce(opened_at, current_date)
   where id = _item returning qty, open_qty, opened_at into _q, _o, _d;

  select price into _p from public.item_prices where item_id = _item;
  insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
  values (_it.lab_id, _item, left(_it.name || ' - pack ouvert', 200), 'out', 1, _uid, _by)
  returning id into _mv;
  insert into public.move_prices (move_id, lab_id, price) values (_mv, _it.lab_id, coalesce(_p, 0));

  return jsonb_build_object('qty', _q, 'open', _o, 'opened', _d);
end $$;

-- 4) Prendre une quantite dans le pack ouvert : le reste du pack baisse et un
-- mouvement de sortie est ecrit dans le journal. La quantite scellee ne bouge pas.
drop function if exists public.take_pack(uuid, numeric);
create or replace function public.take_pack(_item uuid, _qty numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  _it public.items%rowtype;
  _uid uuid := auth.uid();
  _by text;
  _o numeric;
  _p numeric;
  _mv uuid;
begin
  if _qty is null or _qty <= 0 then raise exception 'Quantite invalide'; end if;
  select * into _it from public.items where id = _item for update;
  if not found then raise exception 'Article introuvable'; end if;
  select name into _by from public.members where user_id = _uid and lab_id = _it.lab_id;
  if _by is null or not public.has_perm(_it.lab_id, 'move') then raise exception 'Permission refusee'; end if;
  if _it.open_qty < _qty then raise exception 'Le pack ouvert contient %', _it.open_qty; end if;

  update public.items set open_qty = open_qty - _qty
   where id = _item returning open_qty into _o;

  select price into _p from public.item_prices where item_id = _item;
  insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
  values (_it.lab_id, _item, left(_it.name || ' - usage pack ouvert', 200), 'out', _qty, _uid, _by)
  returning id into _mv;
  insert into public.move_prices (move_id, lab_id, price) values (_mv, _it.lab_id, coalesce(_p, 0));

  return jsonb_build_object('open', _o);
end $$;

-- 5) Droits : seuls les comptes connectes peuvent appeler ces fonctions.
revoke all on function public.use_reagent(uuid, text)  from public, anon;
revoke all on function public.open_pack(uuid, numeric) from public, anon;
revoke all on function public.take_pack(uuid, numeric) from public, anon;
grant execute on function public.use_reagent(uuid, text)  to authenticated;
grant execute on function public.open_pack(uuid, numeric) to authenticated;
grant execute on function public.take_pack(uuid, numeric) to authenticated;

-- 6) Demande a l'API de relire la liste des fonctions.
notify pgrst, 'reload schema';
