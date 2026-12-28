-- =====================================================================
-- MEDLAB : abonnement actif obligatoire pour ecrire
-- A coller en entier dans SQL Editor, puis appuyer sur Run.
-- Peut etre execute plusieurs fois sans danger.
-- Lancez d'abord codes-abonnement.sql : ce script lit la table public.codes.
--
-- Ce que ca fait :
--  1. Un laboratoire sans abonnement actif (la fonction my_sub() ne
--     renvoie ni date de fin future, ni acces illimite) passe en
--     lecture seule.
--  2. Lecture : les membres lisent toujours le stock, les mouvements,
--     les prix et les comptes.
--  3. Ecriture : insertion, modification et suppression sont refusees
--     sur items, item_prices, moves et move_prices. Le refus vient des
--     regles RLS et d'un declencheur (trigger), donc aussi des fonctions
--     create_item, record_move, use_reagent, open_pack et take_pack.
--  4. L'administrateur de la plateforme cree toujours les codes
--     (create_code) et le proprietaire active toujours un code
--     (redeem_code) : ces deux actions ne touchent pas les tables
--     ci-dessus.
--  5. Le service (cle service de la fonction Edge mail) et le SQL Editor
--     ne sont pas bloques : ils n'ont pas de jeton utilisateur.
--
-- ATTENTION : apres ce script, un laboratoire qui n'a jamais active de
-- code passe en lecture seule. Verifiez la liste affichee a la fin :
-- pour chaque laboratoire, "ecriture" doit valoir oui. Sinon, creez un
-- code puis activez-le depuis Parametres -> Abonnement.
-- =====================================================================

-- ---------- 1. Abonnement actif ? ----------
-- Vrai si le laboratoire est illimite, ou si un code active pour lui a
-- une date de fin dans le futur. La colonne "unlimited" est lue via
-- to_jsonb : le script ne casse pas si elle n'existe pas encore.

create or replace function public.has_active_sub(_lab uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select (to_jsonb(l) ->> 'unlimited')::boolean
                     from public.labs l where l.id = _lab), false)
      or exists (select 1 from public.codes
                  where used_by = _lab and ends_at > now());
$$;
revoke all on function public.has_active_sub(uuid) from public, anon;
grant execute on function public.has_active_sub(uuid) to authenticated;

-- ---------- 2. Regles RLS : ecriture seulement avec abonnement actif ----------

drop policy if exists items_update on public.items;
create policy items_update on public.items for update to authenticated
  using (public.has_perm(lab_id, 'edit') and public.has_active_sub(lab_id))
  with check (public.has_perm(lab_id, 'edit') and public.has_active_sub(lab_id));

drop policy if exists items_delete on public.items;
create policy items_delete on public.items for delete to authenticated
  using (public.has_perm(lab_id, 'del') and public.has_active_sub(lab_id));

drop policy if exists prices_insert on public.item_prices;
create policy prices_insert on public.item_prices for insert to authenticated
  with check (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit')
              and public.has_active_sub(lab_id));

drop policy if exists prices_update on public.item_prices;
create policy prices_update on public.item_prices for update to authenticated
  using (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit')
         and public.has_active_sub(lab_id))
  with check (public.has_perm(lab_id, 'prices') and public.has_perm(lab_id, 'edit')
              and public.has_active_sub(lab_id));

-- Les lectures restent ouvertes aux membres : items_select, moves_select,
-- prices_select, move_prices_select ne changent pas.

-- ---------- 3. Declencheur : bloque aussi les fonctions SECURITY DEFINER ----------
-- Les fonctions create_item, record_move, use_reagent, open_pack et
-- take_pack ecrivent dans items, moves et item_prices en contournant les
-- regles RLS. Ce declencheur les arrete aussi.

create or replace function public.require_active_sub() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  _lab uuid;
begin
  -- SQL Editor, cle service, tache planifiee : aucun jeton utilisateur.
  if auth.uid() is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  _lab := case when tg_op = 'DELETE' then old.lab_id else new.lab_id end;
  if _lab is not null and not public.has_active_sub(_lab) then
    raise exception 'Abonnement inactif : laboratoire en lecture seule. Activez un code dans Parametres -> Abonnement.'
      using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then return old; else return new; end if;
end $$;
revoke all on function public.require_active_sub() from public, anon;

drop trigger if exists items_active_sub on public.items;
create trigger items_active_sub
  before insert or update or delete on public.items
  for each row execute function public.require_active_sub();

drop trigger if exists item_prices_active_sub on public.item_prices;
create trigger item_prices_active_sub
  before insert or update or delete on public.item_prices
  for each row execute function public.require_active_sub();

drop trigger if exists moves_active_sub on public.moves;
create trigger moves_active_sub
  before insert or update or delete on public.moves
  for each row execute function public.require_active_sub();

drop trigger if exists move_prices_active_sub on public.move_prices;
create trigger move_prices_active_sub
  before insert or update or delete on public.move_prices
  for each row execute function public.require_active_sub();

-- ---------- 4. Les demandes de code ne sont pas concernees ----------
-- public.code_requests n'a aucune politique RLS : l'application ne peut
-- ni y lire ni y ecrire. Seule la fonction Edge "mail", avec la cle
-- service, enregistre les demandes. Une demande reste donc possible
-- meme quand le laboratoire est en lecture seule : c'est le chemin pour
-- acheter un nouveau code.

notify pgrst, 'reload schema';

-- ---------- Verification : chaque laboratoire et son droit d'ecriture ----------
select l.name                         as laboratoire,
       u.email                        as proprietaire,
       (select jsonb_build_object('plan', c.plan, 'ends_at', c.ends_at)
          from public.codes c
         where c.used_by = l.id and c.ends_at is not null
         order by c.ends_at desc limit 1) as abonnement,
       case when public.has_active_sub(l.id) then 'oui' else 'NON (lecture seule)' end as ecriture
from public.labs l
left join public.members m on m.lab_id = l.id and m.role = 'owner'
left join auth.users u on u.id = m.user_id
order by l.created_at;
