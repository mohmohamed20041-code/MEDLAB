-- =====================================================================
-- MEDLAB : correctifs de securite et de vitesse
-- A coller en entier dans SQL Editor, puis appuyer sur Run.
-- Peut etre execute plusieurs fois sans danger.
--
-- Ce que ca corrige :
--  1. Le code d'inscription etait lisible par n'importe qui sur internet
--     (table app_codes ouverte au public) et ecrit en clair dans le depot
--     GitHub public. Il est desormais illisible et supprime.
--  2. Le code maitre MEDLAB-2026 donnait un abonnement illimite a tous
--     ceux qui le connaissaient. Il est retire. Pour offrir un acces
--     long, creez un code « sur mesure » de 3650 jours.
--  3. Tout proprietaire de laboratoire pouvait creer des codes
--     d'abonnement gratuits. Seul l'administrateur de la plateforme
--     (vous) peut maintenant en creer.
--  4. Tout membre pouvait changer le code d'inscription de tout le monde.
--  5. Les photos de factures etaient telechargees en entier toutes les
--     30 secondes. La liste du stock ne les charge plus.
--
-- Les laboratoires qui ont deja un abonnement illimite le gardent.
-- =====================================================================

-- ---------- 1. Administrateur de la plateforme ----------

create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.platform_admins enable row level security;
revoke all on table public.platform_admins from public, anon, authenticated;

-- Par defaut : le plus ancien compte de la base (le votre). Verifiez le
-- resultat affiche a la fin de ce script.
insert into public.platform_admins (user_id)
select id from auth.users order by created_at asc limit 1
on conflict do nothing;

create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.platform_admins where user_id = auth.uid());
$$;
revoke all on function public.is_platform_admin() from public, anon;
grant execute on function public.is_platform_admin() to authenticated;

-- ---------- 2. Codes d'abonnement : seul l'administrateur en cree ----------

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

-- ---------- 3. Activation d'un code : plus de code maitre, proprietaire seulement ----------

create or replace function public.redeem_code(_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare _uid uuid := auth.uid(); _lab uuid; _r public.codes; _ends timestamptz;
begin
  if _uid is null then raise exception 'Connexion requise'; end if;
  select lab_id into _lab from public.members where user_id = _uid and role = 'owner' limit 1;
  if _lab is null then raise exception 'Reserve au proprietaire du laboratoire'; end if;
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

-- ---------- 4. Ancien code d'inscription : ferme et supprime ----------

drop policy if exists app_codes_select on public.app_codes;
revoke all on table public.app_codes from public, anon, authenticated;
delete from public.app_codes;
revoke all on function public.set_code(text) from public, anon, authenticated;

-- ---------- 5. Liste du stock plus legere : la photo n'est chargee qu'a l'ouverture ----------

alter table public.items
  add column if not exists has_photo boolean generated always as (photo is not null) stored;

notify pgrst, 'reload schema';

-- ---------- Verification : qui est administrateur ? ----------
select u.email as administrateur_de_la_plateforme
from public.platform_admins a join auth.users u on u.id = a.user_id;
