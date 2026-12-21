# Codes d’abonnement — mise en route

Le client demande un code d’un mois ou d’un an depuis l’écran de connexion.
La demande vous arrive par e-mail. Après le paiement, vous appuyez sur un bouton
dans cet e-mail : le code est créé et il part automatiquement au client par e-mail.

Plus besoin du bot WhatsApp, ni d’un deuxième numéro de téléphone.

## Méthode simple (sans e-mail, elle marche tout de suite)

1. Le client ouvre MEDLAB, choisit « 1 mois » ou « 1 an », entre son e-mail,
   puis appuie sur « Demander un code par e-mail ». Le service e-mail n’étant
   pas encore déployé, l’application ouvre WhatsApp avec le message déjà écrit :
   il suffit d’appuyer sur « Envoyer ».
2. Après le paiement, ouvrez MEDLAB → **Paramètres** → **Codes d’abonnement**.
   Choisissez la durée, puis **Créer un code**. Le code s’affiche (exemple
   `MED-7K2P-9QXA`). Appuyez sur **Copier**.
3. Envoyez ce code au client par WhatsApp ou par e-mail.
4. Le client ouvre MEDLAB, appuie sur « Créer un nouveau laboratoire » et entre
   le code dans le champ « Code d’inscription ».

Pour cette méthode, exécutez seulement les blocs SQL « Abonnement » et
« Création de codes » de [schema.sql](schema.sql). Aucune fonction Edge,
aucun compte Brevo.

## Méthode automatique par e-mail (facultative)

Voir la suite de ce guide. Elle demande un compte Brevo et le déploiement de
la fonction Edge `mail`. Tant que la fonction n’est pas déployée, l’application
utilise la méthode simple ci-dessus.

## Ce dont vous avez besoin

1. Un compte **Brevo** (gratuit, 300 e-mails par jour) : https://www.brevo.com
2. Dans Brevo : *Senders, Domains & IPs* → **Senders** → ajoutez votre adresse
   e-mail (par exemple la vôtre) et validez le lien reçu. Aucun nom de domaine
   n’est nécessaire.
3. Dans Brevo : *SMTP & API* → **API Keys** → créez une clé. Gardez-la.

## Le code (déjà écrit)

Le fichier est [supabase/functions/mail/index.ts](supabase/functions/mail/index.ts).

## Les étapes dans Supabase

1. **SQL Editor** → collez le script « Codes par e-mail » à la fin de
   [schema.sql](schema.sql) → **Run**. (Exécutez aussi « Code d’inscription » et
   « Abonnement » si ce n’est pas déjà fait.)
2. **Edge Functions** → *Deploy a new function* → nom `mail` → collez le contenu
   du fichier → **Deploy**.
3. **Edge Functions** → *Secrets* : ajoutez ces clés :
   - `BREVO_KEY` : la clé API Brevo
   - `BREVO_FROM` : l’adresse e-mail validée dans Brevo (celle qui envoie)
   - `ADMIN_EMAIL` : votre adresse, qui reçoit les demandes
   - `ADMIN_TOKEN` : un mot secret que vous inventez, long (ex. 40 lettres et chiffres)
   - `BREVO_NAME` (facultatif) : le nom affiché, par défaut « MEDLAB »
4. L’adresse de la fonction est `https://aahfpustlmdciwgtktak.supabase.co/functions/v1/mail`.
   L’application la connaît déjà.

## Comment ça marche

**Le client** :

1. Il ouvre MEDLAB et clique « Demander un code par e-mail ».
2. Il entre son e-mail, choisit « 1 mois » ou « 1 an », puis valide.
3. Il reçoit un e-mail « Demande reçue » avec le numéro WhatsApp pour payer.
4. Après le paiement, il reçoit son code `MED-XXXX-XXXX` par e-mail.
5. Il entre le code dans le champ « Code d’inscription », sur l’écran
   « Créer un nouveau laboratoire ». À la connexion, le code n’est pas demandé.

**Vous** :

1. Vous recevez un e-mail « demande de code » avec l’adresse du client et la durée.
2. Vous vérifiez le paiement.
3. Vous ouvrez le lien de l’e-mail, puis vous appuyez sur **Envoyer le code par e-mail**.
4. La page affiche le code envoyé. Le client le reçoit tout de suite.

## À savoir

- Le code **MEDLAB-2026** est le code maître illimité : il est accepté par tous
  les laboratoires, autant de fois que vous voulez, et il donne un abonnement
  sans date de fin.
- Les codes payants se prolongent entre eux, mais ils ne changent pas le code maître.
- Un code payant est lié à un seul laboratoire et sert une seule fois.
- Un nouveau code prolonge l’abonnement en cours : les jours s’ajoutent à partir
  de la date de fin actuelle.
- La date de fin s’affiche dans **Paramètres → Abonnement**.
- Une demande par e-mail est limitée à 3 par jour pour la même adresse.
- Un abonnement expiré n’empêche pas encore d’utiliser l’application : elle
  affiche la date de fin et le message « Abonnement expiré ». Si vous voulez
  bloquer l’accès après la date de fin, dites-le.
- Si un e-mail ne part pas, la page de la fonction affiche l’erreur exacte
  (souvent : adresse d’envoi non validée dans Brevo, ou clé API fausse).
