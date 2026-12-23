-- =====================================================================
-- Stock labo : base multi-laboratoires pour Supabase
-- A coller en entier dans SQL Editor, puis appuyer sur Run.
-- Chaque laboratoire est isole : un compte ne voit que les donnees
-- de son propre laboratoire (securite par ligne, RLS).
-- =====================================================================

-- ---------- Tables ----------

create table public.labs (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 120),
  cur         text not null default 'DA' check (char_length(cur) <= 10),
  created_at  timestamptz not null default now()
);

create table public.members (
  lab_id      uuid not null references public.labs(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  role        text not null default 'member' check (role in ('owner', 'member')),
  name        text not null check (char_length(name) between 1 and 80),
  email       text,
  perms       jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now(),
  primary key (lab_id, user_id)
);
-- un compte appartient a un seul laboratoire, et un laboratoire a un seul proprietaire
create unique index members_one_lab_per_user  on public.members (user_id);
create unique index members_one_owner_per_lab on public.members (lab_id) where role = 'owner';

create table public.items (
  id          uuid primary key default gen_random_uuid(),
  lab_id      uuid not null references public.labs(id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 200),
  cat         text check (char_length(cat) <= 60),
  lot         text check (char_length(lot) <= 100),
  code        text check (char_length(code) <= 60),
  qty         numeric not null default 0 check (qty >= 0),
  unit        text not null default 'pcs' check (char_length(unit) <= 20),
  min_qty     numeric not null default 1 check (min_qty >= 0),
  exp         date,
  loc         text check (char_length(loc) <= 200),
  machine     text check (char_length(machine) <= 100),
  photo       text, -- photo de la facture (image JPEG, data URL base64)
  r1      numeric not null default 0 check (r1 >= 0),     -- R1 restants dans la boite ouverte
  r2      numeric not null default 0 check (r2 >= 0),     -- R2 restants dans la boite ouverte
  r1_box  numeric not null default 0 check (r1_box >= 0), -- R1 dans une boite fermee
  r2_box  numeric not null default 0 check (r2_box >= 0), -- R2 dans une boite fermee
  opened_at  date,   -- date d'ouverture du pack en cours
  open_qty   numeric not null default 0 check (open_qty >= 0), -- reste dans le pack ouvert
  stab_days  int not null default 0 check (stab_days between 0 and 365), -- stabilite apres ouverture
  qc_lot     text check (char_length(qc_lot) <= 60),  -- dernier lot QC / calibration
  qc_date    date,   -- date du dernier QC / calibration
  created_at  timestamptz not null default now()
);
create index items_lab_idx on public.items (lab_id);
create unique index items_lab_code_idx on public.items (lab_id, code) where code is not null;

-- les prix sont dans une table a part : visibles seulement avec la permission "prices"
create table public.item_prices (
  item_id  uuid primary key references public.items(id) on delete cascade,
  lab_id   uuid not null references public.labs(id) on delete cascade,
  price    numeric not null default 0 check (price >= 0)
);

create table public.moves (
  id         uuid primary key default gen_random_uuid(),
  lab_id     uuid not null references public.labs(id) on delete cascade,
  item_id    uuid references public.items(id) on delete set null,
  item_name  text not null,
  type       text not null check (type in ('in', 'out')),
  qty        numeric not null check (qty > 0),
  by_user    uuid,
  by_name    text,
  created_at timestamptz not null default now()
);
create index moves_lab_idx  on public.moves (lab_id, created_at desc);
create index moves_item_idx on public.moves (item_id);

-- le prix de chaque mouvement est aussi dans une table a part (permission "prices")
create table public.move_prices (
  move_id  uuid primary key references public.moves(id) on delete cascade,
  lab_id   uuid not null references public.labs(id) on delete cascade,
  price    numeric not null default 0 check (price >= 0)
);

-- ---------- Fonctions d'aide (utilisees par les regles de securite) ----------

create function public.is_member(_lab uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members where lab_id = _lab and user_id = auth.uid());
$$;

create function public.is_owner(_lab uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members
                 where lab_id = _lab and user_id = auth.uid() and role = 'owner');
$$;

create function public.has_perm(_lab uuid, _perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.members m
    where m.lab_id = _lab and m.user_id = auth.uid()
      and (m.role = 'owner' or coalesce((m.perms ->> _perm)::boolean, false))
  );
$$;

create function public.clean_perms(_p jsonb) returns jsonb
language sql immutable set search_path = public as $$
  select jsonb_build_object(
    'prices',  coalesce((_p ->> 'prices')::boolean,  false),
    'add',     coalesce((_p ->> 'add')::boolean,     false),
    'edit',    coalesce((_p ->> 'edit')::boolean,    false),
    'del',     coalesce((_p ->> 'del')::boolean,     false),
    'move',    coalesce((_p ->> 'move')::boolean,    false),
    'reports', coalesce((_p ->> 'reports')::boolean, false)
  );
$$;

-- ---------- Regles de securite par ligne (RLS) ----------

alter table public.labs        enable row level security;
alter table public.members     enable row level security;
alter table public.items       enable row level security;
alter table public.item_prices enable row level security;
alter table public.moves       enable row level security;
alter table public.move_prices enable row level security;

create policy labs_select on public.labs for select to authenticated
  using (public.is_member(id));
create policy labs_update on public.labs for update to authenticated
  using (public.is_owner(id)) with check (public.is_owner(id));

create policy members_select on public.members for select to authenticated
  using (user_id = auth.uid() or public.is_owner(lab_id));

create policy items_select on public.items for select to authenticated
  using (public.is_member(lab_id));
create policy items_update on public.items for update to authenticated
  using (public.has_perm(lab_id, 'edit')) with check (public.has_perm(lab_id, 'edit'));
create policy items_delete on public.items for delete to authenticated
  using (public.has_perm(lab_id, 'del'));

create policy prices_select on public.item_prices for select to authenticated
  using (public.has_perm(lab_id, 'prices'));
create policy prices_insert on public.item_prices for insert to authenticated
  with check (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit'));
create policy prices_update on public.item_prices for update to authenticated
  using (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit'))
  with check (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit'));

create policy moves_select on public.moves for select to authenticated
  using (public.has_perm(lab_id, 'reports'));
create policy move_prices_select on public.move_prices for select to authenticated
  using (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'reports'));

-- ---------- Droits d'acces a l'API (rien n'est ouvert aux visiteurs non connectes) ----------

grant usage on schema public to authenticated;
grant select on public.labs to authenticated;
grant update (name, cur) on public.labs to authenticated;
grant select on public.members to authenticated;
grant select, delete on public.items to authenticated;
grant update (name, cat, lot, code, qty, unit, min_qty, exp, loc, machine, photo, r1, r2, r1_box, r2_box,
              opened_at, open_qty, stab_days, qc_lot, qc_date) on public.items to authenticated;
grant select, insert, update on public.item_prices to authenticated;
grant select on public.moves to authenticated;
grant select on public.move_prices to authenticated;

-- ---------- Actions (fonctions appelees par la page) ----------

-- Creer un laboratoire : le compte connecte en devient le proprietaire.
create function public.create_lab(_lab_name text, _my_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  _uid uuid := auth.uid();
  _lab uuid;
  _email text;
begin
  if _uid is null then raise exception 'Connexion requise'; end if;
  if trim(coalesce(_lab_name, '')) = '' or trim(coalesce(_my_name, '')) = '' then
    raise exception 'Nom du laboratoire et votre nom sont requis';
  end if;
  if exists (select 1 from public.members where user_id = _uid) then
    raise exception 'Ce compte appartient deja a un laboratoire';
  end if;
  select email into _email from auth.users where id = _uid;
  insert into public.labs (name) values (left(trim(_lab_name), 120)) returning id into _lab;
  insert into public.members (lab_id, user_id, role, name, email, perms)
  values (_lab, _uid, 'owner', left(trim(_my_name), 80), _email,
          '{"prices":true,"add":true,"edit":true,"del":true,"move":true,"reports":true}');
  return _lab;
end $$;

-- Rattacher un compte secondaire (cree il y a moins de 15 minutes) au laboratoire du proprietaire.
create function public.add_member(_user uuid, _name text, _perms jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  _lab uuid;
  _created timestamptz;
  _email text;
begin
  select lab_id into _lab from public.members where user_id = auth.uid() and role = 'owner';
  if _lab is null then raise exception 'Reserve au proprietaire du laboratoire'; end if;
  if trim(coalesce(_name, '')) = '' then raise exception 'Nom requis'; end if;
  select created_at, email into _created, _email from auth.users where id = _user;
  if _created is null then raise exception 'Compte introuvable'; end if;
  if _created < now() - interval '15 minutes' then raise exception 'Ce compte n''est pas un nouveau compte'; end if;
  if exists (select 1 from public.members where user_id = _user) then
    raise exception 'Ce compte appartient deja a un laboratoire';
  end if;
  insert into public.members (lab_id, user_id, role, name, email, perms)
  values (_lab, _user, 'member', left(trim(_name), 80), _email, public.clean_perms(_perms));
end $$;

-- Modifier le nom et les permissions d'un compte secondaire.
create function public.update_member(_user uuid, _name text, _perms jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare _lab uuid;
begin
  select lab_id into _lab from public.members where user_id = auth.uid() and role = 'owner';
  if _lab is null then raise exception 'Reserve au proprietaire du laboratoire'; end if;
  if trim(coalesce(_name, '')) = '' then raise exception 'Nom requis'; end if;
  update public.members
     set name = left(trim(_name), 80), perms = public.clean_perms(_perms)
   where lab_id = _lab and user_id = _user and role = 'member';
  if not found then raise exception 'Compte introuvable'; end if;
end $$;

-- Retirer un compte secondaire du laboratoire.
create function public.remove_member(_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare _lab uuid;
begin
  select lab_id into _lab from public.members where user_id = auth.uid() and role = 'owner';
  if _lab is null then raise exception 'Reserve au proprietaire du laboratoire'; end if;
  delete from public.members where lab_id = _lab and user_id = _user and role = 'member';
  if not found then raise exception 'Compte introuvable'; end if;
end $$;

-- Creer un article (avec son entree de stock initiale).
create function public.create_item(
  _name text, _cat text, _lot text, _code text, _qty numeric, _unit text,
  _min numeric, _price numeric, _exp date, _loc text, _machine text
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  _uid uuid := auth.uid();
  _lab uuid;
  _by text;
  _id uuid;
  _mv uuid;
  _p numeric := 0;
begin
  select lab_id, name into _lab, _by from public.members where user_id = _uid;
  if _lab is null or not public.has_perm(_lab, 'add') then raise exception 'Permission refusee'; end if;
  if trim(coalesce(_name, '')) = '' then raise exception 'Nom requis'; end if;
  if coalesce(_qty, 0) < 0 then raise exception 'Quantite invalide'; end if;

  insert into public.items (lab_id, name, cat, lot, code, qty, unit, min_qty, exp, loc, machine)
  values (
    _lab, left(trim(_name), 200), left(trim(coalesce(_cat, '')), 60), left(trim(coalesce(_lot, '')), 100),
    nullif(left(trim(coalesce(_code, '')), 60), ''), coalesce(_qty, 0),
    coalesce(nullif(left(trim(coalesce(_unit, '')), 20), ''), 'pcs'), greatest(coalesce(_min, 0), 0),
    _exp, left(trim(coalesce(_loc, '')), 200), nullif(left(trim(coalesce(_machine, '')), 100), '')
  ) returning id into _id;

  if public.has_perm(_lab, 'prices') then
    _p := greatest(coalesce(_price, 0), 0);
    insert into public.item_prices (item_id, lab_id, price) values (_id, _lab, _p);
  end if;

  if coalesce(_qty, 0) > 0 then
    insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
    values (_lab, _id, left(trim(_name), 200), 'in', _qty, _uid, _by) returning id into _mv;
    insert into public.move_prices (move_id, lab_id, price) values (_mv, _lab, _p);
  end if;
  return _id;
end $$;

-- Entree ou sortie de stock : met a jour la quantite et ecrit l'historique
-- (date, utilisateur, valeur) en une seule operation.
create function public.record_move(_item uuid, _type text, _qty numeric, _price numeric default null)
returns numeric
language plpgsql security definer set search_path = public as $$
declare
  _uid uuid := auth.uid();
  _it public.items%rowtype;
  _by text;
  _p numeric;
  _newq numeric;
  _mv uuid;
begin
  if _type not in ('in', 'out') then raise exception 'Type invalide'; end if;
  if _qty is null or _qty <= 0 then raise exception 'Quantite invalide'; end if;

  select * into _it from public.items where id = _item for update;
  if not found then raise exception 'Article introuvable'; end if;
  select name into _by from public.members where user_id = _uid and lab_id = _it.lab_id;
  if _by is null or not public.has_perm(_it.lab_id, 'move') then raise exception 'Permission refusee'; end if;
  if _type = 'out' and _qty > _it.qty then
    raise exception 'Quantite superieure au stock (%)', _it.qty;
  end if;

  select price into _p from public.item_prices where item_id = _item;
  _p := coalesce(_p, 0);
  if _price is not null and _price >= 0 and public.has_perm(_it.lab_id, 'prices') then
    _p := _price;
    if _type = 'in' then
      insert into public.item_prices (item_id, lab_id, price) values (_item, _it.lab_id, _p)
      on conflict (item_id) do update set price = excluded.price;
    end if;
  end if;

  _newq := case when _type = 'in' then _it.qty + _qty else _it.qty - _qty end;
  update public.items set qty = _newq where id = _item;
  insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
  values (_it.lab_id, _item, _it.name, _type, _qty, _uid, _by) returning id into _mv;
  insert into public.move_prices (move_id, lab_id, price) values (_mv, _it.lab_id, _p);
  return _newq;
end $$;

-- Utiliser un R1, un R2, ou ouvrir une boite fermee (reactif en deux parties).
-- R1 par boite et R2 par boite sont dans r1_box / r2_box ; les restants
-- de la boite ouverte sont dans r1 / r2. La quantite (qty) compte les boites
-- fermees. Renvoie les nouveaux restants.
create function public.use_reagent(_item uuid, _part text) returns jsonb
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
    update public.items set qty = qty - 1, r1 = r1 + _it.r1_box, r2 = r2 + _it.r2_box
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
revoke all on function public.use_reagent(uuid, text) from public, anon;
grant execute on function public.use_reagent(uuid, text) to authenticated;

-- ---------- Seules les fonctions utiles sont appelables, et seulement par les comptes connectes ----------

revoke all on function public.is_member(uuid)            from public, anon;
revoke all on function public.is_owner(uuid)             from public, anon;
revoke all on function public.has_perm(uuid, text)       from public, anon;
revoke all on function public.clean_perms(jsonb)         from public, anon;
revoke all on function public.create_lab(text, text)     from public, anon;
revoke all on function public.add_member(uuid, text, jsonb)    from public, anon;
revoke all on function public.update_member(uuid, text, jsonb) from public, anon;
revoke all on function public.remove_member(uuid)        from public, anon;
revoke all on function public.create_item(text, text, text, text, numeric, text, numeric, numeric, date, text, text) from public, anon;
revoke all on function public.record_move(uuid, text, numeric, numeric) from public, anon;

grant execute on function public.is_member(uuid)         to authenticated;
grant execute on function public.is_owner(uuid)          to authenticated;
grant execute on function public.has_perm(uuid, text)    to authenticated;
grant execute on function public.create_lab(text, text)  to authenticated;
grant execute on function public.add_member(uuid, text, jsonb)    to authenticated;
grant execute on function public.update_member(uuid, text, jsonb) to authenticated;
grant execute on function public.remove_member(uuid)     to authenticated;
grant execute on function public.create_item(text, text, text, text, numeric, text, numeric, numeric, date, text, text) to authenticated;
grant execute on function public.record_move(uuid, text, numeric, numeric) to authenticated;

-- =====================================================================
-- Mise a jour : photo de la facture et R1 / R2 des reactifs.
-- A coller seul dans SQL Editor si la base existe deja, puis appuyer sur Run.
-- =====================================================================

alter table public.items add column if not exists photo text;
alter table public.items add column if not exists r1     numeric not null default 0;
alter table public.items add column if not exists r2     numeric not null default 0;
alter table public.items add column if not exists r1_box numeric not null default 0;
alter table public.items add column if not exists r2_box numeric not null default 0;
grant update (photo, r1, r2, r1_box, r2_box) on public.items to authenticated;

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
    update public.items set qty = qty - 1, r1 = r1 + _it.r1_box, r2 = r2 + _it.r2_box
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
revoke all on function public.use_reagent(uuid, text) from public, anon;
grant execute on function public.use_reagent(uuid, text) to authenticated;

-- =====================================================================
-- Code d'inscription (ajout) : lisible sans connexion pour l'ecran de
-- connexion, modifiable dans l'onglet Parametres par le proprietaire.
-- A coller seul dans SQL Editor si la base existe deja.
-- =====================================================================

create table if not exists public.app_codes (
  id    int primary key default 1 check (id = 1),
  code  text not null check (char_length(trim(code)) between 4 and 40)
);
alter table public.app_codes enable row level security;
drop policy if exists app_codes_select on public.app_codes;
create policy app_codes_select on public.app_codes for select to anon, authenticated using (true);
grant select on public.app_codes to anon, authenticated;

insert into public.app_codes (id, code) values (1, 'MEDLAB-2026') on conflict (id) do nothing;

-- Code maitre illimite : un laboratoire qui entre MEDLAB-2026 n'a plus de
-- date de fin d'abonnement.
alter table public.labs add column if not exists unlimited boolean not null default false;

create or replace function public.set_code(_code text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.members where user_id = auth.uid()) then
    raise exception 'Connexion requise';
  end if;
  if char_length(trim(coalesce(_code, ''))) < 4 then
    raise exception 'Code trop court (4 caracteres minimum)';
  end if;
  insert into public.app_codes (id, code) values (1, upper(trim(_code)))
  on conflict (id) do update set code = excluded.code;
end $$;
revoke all on function public.set_code(text) from public, anon;
grant execute on function public.set_code(text) to authenticated;

-- =====================================================================
-- Abonnement : codes d'un mois, d'un an ou sur mesure (ajout).
-- La fonction Edge "mail" ecrit dans public.codes. L'application envoie le code
-- a la connexion : redeem_code() enregistre la date de fin.
-- A coller seul dans SQL Editor si la base existe deja.
-- =====================================================================

create table if not exists public.codes (
  code       text primary key,
  plan       text not null default 'mois' check (plan in ('mois', 'an', 'perso')),
  days       int  not null check (days between 1 and 3650),
  note       text,
  created_at timestamptz not null default now(),
  used_by    uuid references public.labs(id) on delete set null,
  used_at    timestamptz,
  ends_at    timestamptz
);
alter table public.codes enable row level security;
-- Aucune politique : personne ne lit ni n'ecrit sans passer par le bot.

create or replace function public.redeem_code(_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare _uid uuid := auth.uid(); _lab uuid; _r public.codes; _ends timestamptz;
begin
  if _uid is null then raise exception 'Connexion requise'; end if;
  select lab_id into _lab from public.members where user_id = _uid limit 1;
  if _lab is null then raise exception 'Aucun laboratoire'; end if;
  -- Code maitre illimite : accepte par tous les laboratoires, sans date de fin.
  if upper(btrim(_code)) = 'MEDLAB-2026' then
    update public.labs set unlimited = true where id = _lab;
    return jsonb_build_object('ok', true, 'plan', 'illimite', 'unlimited', true);
  end if;
  select * into _r from public.codes where code = upper(btrim(_code));
  if not found then return jsonb_build_object('ok', false, 'reason', 'unknown'); end if;
  if _r.used_by is not null and _r.used_by <> _lab then
    return jsonb_build_object('ok', false, 'reason', 'used');
  end if;
  if _r.used_by is null then
    select max(ends_at) into _ends from public.codes where used_by = _lab;
    _ends := greatest(now(), coalesce(_ends, now())) + (_r.days || ' days')::interval;
    update public.codes set used_by = _lab, used_at = now(), ends_at = _ends where code = _r.code;
    _r.ends_at := _ends;
  end if;
  return jsonb_build_object('ok', true, 'plan', _r.plan, 'ends_at', _r.ends_at);
end $$;

create or replace function public.my_sub() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare _lab uuid; _r record;
begin
  select lab_id into _lab from public.members where user_id = auth.uid() limit 1;
  if _lab is null then return '{}'::jsonb; end if;
  if exists (select 1 from public.labs where id = _lab and unlimited) then
    return jsonb_build_object('plan', 'illimite', 'unlimited', true);
  end if;
  select plan, ends_at into _r from public.codes
    where used_by = _lab and ends_at is not null order by ends_at desc limit 1;
  if not found then return '{}'::jsonb; end if;
  return jsonb_build_object('plan', _r.plan, 'ends_at', _r.ends_at);
end $$;

revoke all on function public.redeem_code(text) from public, anon;
revoke all on function public.my_sub() from public, anon;
grant execute on function public.redeem_code(text) to authenticated;
grant execute on function public.my_sub() to authenticated;

-- =====================================================================
-- Codes par e-mail : le client demande un code depuis l'ecran de
-- connexion. La fonction Edge "mail" enregistre la demande, previent le
-- service par e-mail, puis envoie le code au client apres le paiement.
-- A coller seul dans SQL Editor si la base existe deja.
-- =====================================================================

create table if not exists public.code_requests (
  id         uuid primary key default gen_random_uuid(),
  email      text not null check (position('@' in email) > 1),
  plan       text not null check (plan in ('mois', 'an', 'perso')),
  days       int  not null check (days between 1 and 3650),
  token      text not null,
  created_at timestamptz not null default now(),
  sent_at    timestamptz,
  code       text
);
alter table public.code_requests enable row level security;
-- Aucune politique : seul le service (cle service de la fonction Edge) lit
-- et ecrit les demandes. L'application n'y accede jamais directement.
create index if not exists code_requests_email_idx
  on public.code_requests (email, created_at desc);
revoke all on table public.code_requests from public, anon, authenticated;

-- =====================================================================
-- Creation d'un code d'abonnement par le proprietaire, ou par un compte
-- qui a la permission "prices" (sans e-mail). Parametres ->
-- "Codes d'abonnement" -> Creer un code, puis envoyer le code au client.
-- A coller seul dans SQL Editor.
-- =====================================================================

create or replace function public.create_code(_plan text, _days int default 30, _note text default null)
returns text
language plpgsql security definer set search_path = public as $$
declare
  _lab uuid;
  _p text := lower(coalesce(_plan, 'mois'));
  _d int;
  _c text;
  _i int;
begin
  select lab_id into _lab from public.members where user_id = auth.uid();
  if _lab is null or not public.has_perm(_lab, 'prices') then
    raise exception 'Reserve au proprietaire ou a un compte autorise aux prix';
  end if;
  if _p not in ('mois', 'an', 'perso') then raise exception 'Plan invalide'; end if;
  _d := case when _p = 'an' then 365 when _p = 'mois' then 30 else coalesce(_days, 0) end;
  if _d < 1 or _d > 3650 then raise exception 'Duree invalide (1 a 3650 jours)'; end if;

  for _i in 1..5 loop
    _c := 'MED-' || upper(substr(md5(random()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
    begin
      insert into public.codes (code, plan, days, note)
      values (_c, _p, _d, nullif(left(trim(coalesce(_note, '')), 120), ''));
      return _c;
    exception when unique_violation then
      null;
    end;
  end loop;
  raise exception 'Reessayez';
end $$;
revoke all on function public.create_code(text, int, text) from public, anon;
grant execute on function public.create_code(text, int, text) to authenticated;

-- =====================================================================
-- Mise a jour : pack ouvert (in-use), controle QC / calibration, et journal
-- des mouvements de pack.
-- A coller seul dans SQL Editor si la base existe deja, puis appuyer sur Run.
-- =====================================================================

alter table public.items add column if not exists opened_at date;
alter table public.items add column if not exists open_qty  numeric not null default 0;
alter table public.items add column if not exists stab_days int not null default 0;
alter table public.items add column if not exists qc_lot    text;
alter table public.items add column if not exists qc_date   date;
grant update (opened_at, open_qty, stab_days, qc_lot, qc_date) on public.items to authenticated;

-- Ouvrir un pack : la quantite scellee baisse de 1, le contenu passe dans le
-- pack ouvert, et un mouvement de sortie est ecrit dans le journal.
create or replace function public.open_pack(_item uuid, _qty numeric)
returns jsonb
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

-- Prendre une quantite dans le pack ouvert : le reste du pack baisse et un
-- mouvement de sortie est ecrit dans le journal. La quantite scellee ne bouge pas.
create or replace function public.take_pack(_item uuid, _qty numeric)
returns jsonb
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
  if _it.open_qty < _qty then
    raise exception 'Le pack ouvert contient %', _it.open_qty;
  end if;

  update public.items set open_qty = open_qty - _qty
   where id = _item returning open_qty into _o;

  select price into _p from public.item_prices where item_id = _item;
  insert into public.moves (lab_id, item_id, item_name, type, qty, by_user, by_name)
  values (_it.lab_id, _item, left(_it.name || ' - usage pack ouvert', 200), 'out', _qty, _uid, _by)
  returning id into _mv;
  insert into public.move_prices (move_id, lab_id, price) values (_mv, _it.lab_id, coalesce(_p, 0));

  return jsonb_build_object('open', _o);
end $$;
revoke all on function public.open_pack(uuid, numeric) from public, anon;
revoke all on function public.take_pack(uuid, numeric) from public, anon;
grant execute on function public.open_pack(uuid, numeric) to authenticated;
grant execute on function public.take_pack(uuid, numeric) to authenticated;
