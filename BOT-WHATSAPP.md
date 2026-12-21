# Bot WhatsApp MEDLAB — mise en route

Le bot répond sur WhatsApp et crée les codes d’abonnement (1 mois, 1 an, ou sur mesure).

## Ce dont vous avez besoin

1. **Un numéro WhatsApp pour le bot.** Le numéro `+213 540 63 09 96` que vous avez donné est votre WhatsApp normal. Un numéro mis sur l’API WhatsApp Business ne peut plus servir dans l’application WhatsApp. Prenez un deuxième numéro (une autre carte SIM) pour le bot.
2. **Un compte Meta for Developers** (gratuit) : https://developers.facebook.com → *My Apps* → *Create App* → type *Business*.
3. Dans l’app : ajoutez le produit **WhatsApp**, puis créez un **WhatsApp Business Account** avec le numéro du bot.
4. Récupérez : le **Phone number ID** et un **jeton permanent** (System User token dans Business Settings, avec la permission `whatsapp_business_messaging`).

## Le code du bot (déjà écrit)

Le fichier est [supabase/functions/whatsapp/index.ts](supabase/functions/whatsapp/index.ts).

## Les étapes dans Supabase

1. SQL Editor : exécutez le script **« Abonnement »** à la fin de [schema.sql](schema.sql).
2. Edge Functions → **Create / Deploy a new function** → nom `whatsapp` → collez le contenu du fichier → **Deploy**.
3. Edge Functions → Secrets : ajoutez ces clés :
   - `WA_TOKEN` : votre jeton Meta
   - `WA_PHONE_ID` : le Phone number ID
   - `VERIFY_TOKEN` : un mot secret que vous inventez (ex. `MEDLAB-BOT-2026`)
   - `ADMIN_PHONE` : votre numéro à vous, sans `+` (ex. `213540630996`)
4. Copiez l’URL de la fonction : `https://aahfpustlmdciwgtktak.supabase.co/functions/v1/whatsapp`
5. Dans Meta → WhatsApp → Configuration → Webhook :
   - Callback URL : l’URL copiée
   - Verify token : la même valeur que `VERIFY_TOKEN`
   - Cliquez **Verify and save**, puis abonnez-vous au champ **messages**.

## Comment ça marche

**Vous écrivez au bot** (depuis le numéro `ADMIN_PHONE`) :

- `mois` → code pour 30 jours
- `an` → code pour 365 jours
- `45` → code sur mesure pour 45 jours
- `liste` → les 10 derniers codes, avec « libre » ou « utilisé »

Le bot répond avec un code du type `MED-A7K3-9PQX`.

**Le client** :

- Il écrit au bot : il reçoit les explications (abonnement 1 mois ou 1 an).
- Après paiement, vous lui envoyez le code.
- Il entre le code à la connexion dans MEDLAB. Le code se lie à son laboratoire, une seule fois.
- L’abonnement se prolonge automatiquement quand il entre un nouveau code.
- La date de fin s’affiche dans **Paramètres → Abonnement**.

## À savoir

- Un code est lié à un seul laboratoire. Un autre laboratoire ne peut pas le réutiliser.
- Pour l’instant, un abonnement expiré ne bloque pas l’application : il affiche la date de fin et le message « Abonnement expiré ». Si vous voulez bloquer l’accès après la date de fin, dites-le.
- Les messages du bot vers les clients sont soumis aux règles WhatsApp (fenêtre de 24 h après le message du client). Pour écrire le premier à un client, il faut un modèle de message validé par Meta.
