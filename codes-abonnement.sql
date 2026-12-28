-- =====================================================================
-- MEDLAB : codes d'abonnement (installation manquante)
-- A coller en entier dans SQL Editor, puis appuyer sur Run.
-- Peut etre execute plusieurs fois sans danger.
--
-- Pourquoi ce fichier : dans votre base, la table public.codes et les
-- fonctions create_code(), redeem_code() et my_sub() n'existent pas.
-- C'est pour cela que "Creer un code" ne marche pas.
--
-- Ce que ce script cree :
--  1. La table public.codes (les codes d'abonnement).
--  2. L'administrateur de la plateforme (public.platform_admins) et
--     public.is_platform_admin(). Seul cet administrateur cree des codes.
--  3. public.create_code() : cree un code d'un mois, d'un an ou sur mesure.
--  4. public.redeem_code() : active un code pour le laboratoire.
--  5. public.my_sub() : l'application lit la date de fin de l'abonnement.
--
-- Ordre conseille : lancer ce fichier AVANT abonnement-actif.sql, car
-- has_active_sub() lit la table public.codes.
-- =====================================================================

-- ---------- 1. Table des codes ----------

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
-- Aucune politique : personne ne lit ni n'ecrit dans cette table sans
-- passer par create_code() ou redeem_code(). Le service des codes
-- (fonction Edge mail) y ecrit avec la cle service.

-- ---------- 2. Administrateur de la plateforme ----------

create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.platform_admins enable row level security;
revoke all on table public.platform_admins from public, anon, authenticated;

-- Premier compte de la base (le votre), ajoute une seule fois.
insert into public.platform_admins (user_id)
select id from auth.users order by created_at asc limit 1
on conflict do nothing;

-- Votre compte, si l'e-mail existe dans la base.
insert into public.platform_admins (user_id)
select id from auth.users where lower(email) = 'mohmohamed20041@gmail.com'
on conflict do nothing;

create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.platform_admins where user_id = auth.uid());
$$;
revoke all on function public.is_platform_admin() from public, anon;
grant execute on function public.is_platform_admin() to authenticated;

-- ---------- 3. Creation d'un code (administrateur seulement) ----------

create or replace function public.create_code(_plan text, _days int default 30, _note text default null)
returns text
language plpgsql security definer set search_path = public as $$
declare
  _p text := lower(coalesce(_plan, 'mois'));
  _d int;
  _c text;
  _i int;
begin
  if not public.is_platform_admin() then
    raise exception 'Reserve a l''administrateur de la plateforme';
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

-- ---------- 4. Activation d'un code ----------
-- Enregistre la date de fin pour le laboratoire du compte connecte.
-- Un nouveau code prolonge l'abonnement en cours.

create or replace function public.redeem_code(_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  _uid uuid := auth.uid();
  _lab uuid;
  _r public.codes;
  _ends timestamptz;
begin
  if _uid is null then raise exception 'Connexion requise'; end if;
  select lab_id into _lab from public.members where user_id = _uid limit 1;
  if _lab is null then raise exception 'Aucun laboratoire'; end if;
  if not (exists (select 1 from public.members where user_id = _uid and lab_id = _lab and role = 'owner')
          or public.has_perm(_lab, 'prices')) then
    raise exception 'Reserve au proprietaire du laboratoire';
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
revoke all on function public.redeem_code(text) from public, anon;
grant execute on function public.redeem_code(text) to authenticated;

-- ---------- 5. Abonnement du laboratoire (lu par l'application) ----------
-- La colonne labs.unlimited n'existe pas dans votre base : elle est lue
-- via to_jsonb, donc le script marche avec ou sans elle.

create or replace function public.my_sub() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  _lab uuid;
  _r record;
begin
  select lab_id into _lab from public.members where user_id = auth.uid() limit 1;
  if _lab is null then return '{}'::jsonb; end if;
  if coalesce((select (to_jsonb(l) ->> 'unlimited')::boolean
                 from public.labs l where l.id = _lab), false) then
    return jsonb_build_object('plan', 'illimite', 'unlimited', true);
  end if;
  select plan, ends_at into _r from public.codes
    where used_by = _lab and ends_at is not null order by ends_at desc limit 1;
  if not found then return '{}'::jsonb; end if;
  return jsonb_build_object('plan', _r.plan, 'ends_at', _r.ends_at);
end $$;
revoke all on function public.my_sub() from public, anon;
grant execute on function public.my_sub() to authenticated;

notify pgrst, 'reload schema';

-- ---------- Verification ----------
-- Doit afficher votre e-mail comme administrateur, et la table des codes.
select u.email as administrateur_de_la_plateforme
from public.platform_admins a join auth.users u on u.id = a.user_id;

select count(*) as codes_en_base, count(used_by) as codes_actives
from public.codes;
