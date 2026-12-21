// MEDLAB — codes d'abonnement par e-mail (Supabase Edge Function).
//
// Le client demande un code depuis l'ecran de connexion :
//   POST { action: "request", email, plan: "mois" | "an", days? }
// La fonction enregistre la demande (table public.code_requests), previent le
// service, et donne un lien pour envoyer le code apres le paiement.
//
// Le service ouvre le lien recu par e-mail, puis appuie sur le bouton :
//   GET  ?send=<id>&t=<token>   -> page de confirmation
//   POST action=send, id, t     -> cree le code et l'envoie au client
//
// Secrets : BREVO_KEY, BREVO_FROM, ADMIN_EMAIL, ADMIN_TOKEN.
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis par Supabase.

const SB_URL = (Deno.env.get("SUPABASE_URL") || "").replace(/\/$/, "");
const SVC_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const BREVO_KEY = Deno.env.get("BREVO_KEY") || "";
const FROM = Deno.env.get("BREVO_FROM") || "";
const FROM_NAME = Deno.env.get("BREVO_NAME") || "MEDLAB";
const ADMIN_EMAIL = Deno.env.get("ADMIN_EMAIL") || "";
const ADMIN_TOKEN = Deno.env.get("ADMIN_TOKEN") || "";
const PHONE = "+213 540 63 09 96";

const PLANS: Record<string, number> = { mois: 30, an: 365 };

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
};

const json = (o: unknown, s = 200) =>
  new Response(JSON.stringify(o), { status: s, headers: { ...cors, "content-type": "application/json" } });
const html = (t: string, s = 200) =>
  new Response(t, { status: s, headers: { ...cors, "content-type": "text/html; charset=utf-8" } });

const esc = (s: unknown) =>
  String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));

async function rest(path: string, init: RequestInit = {}) {
  const r = await fetch(SB_URL + "/rest/v1/" + path, {
    ...init,
    headers: {
      apikey: SVC_KEY,
      authorization: "Bearer " + SVC_KEY,
      "content-type": "application/json",
      prefer: "return=representation",
      ...(init.headers || {}),
    },
  });
  const txt = await r.text();
  let data: unknown = null;
  try {
    data = txt ? JSON.parse(txt) : null;
  } catch {
    data = txt;
  }
  if (!r.ok) throw new Error("Base " + r.status + " : " + String(txt).slice(0, 200));
  return data as any;
}

async function mail(to: string, subject: string, body: string) {
  if (!BREVO_KEY || !FROM) throw new Error("BREVO_KEY ou BREVO_FROM manque dans les secrets de la fonction.");
  const r = await fetch("https://api.brevo.com/v3/smtp/email", {
    method: "POST",
    headers: { "api-key": BREVO_KEY, "content-type": "application/json", accept: "application/json" },
    body: JSON.stringify({
      sender: { email: FROM, name: FROM_NAME },
      to: [{ email: to }],
      subject,
      htmlContent: body,
    }),
  });
  if (!r.ok) throw new Error("Envoi e-mail " + r.status + " : " + (await r.text()).slice(0, 200));
}

function newCode() {
  const A = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
  const b = crypto.getRandomValues(new Uint8Array(8));
  const p = (a: Uint8Array) => [...a].map((x) => A[x % A.length]).join("");
  return "MED-" + p(b.slice(0, 4)) + "-" + p(b.slice(4));
}

function newToken() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
}

const planLabel = (plan: string, days: number) =>
  plan === "an" ? "1 an (365 jours)" : plan === "mois" ? "1 mois (30 jours)" : days + " jours";

function page(title: string, inner: string) {
  return `<!doctype html><html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(title)}</title>
<style>body{font:16px/1.5 system-ui,-apple-system,Roboto,sans-serif;background:#f3f6f5;color:#14302b;margin:0;padding:20px}
main{max-width:480px;margin:6vh auto;background:#fff;border:1px solid #d3dfdc;border-radius:12px;padding:20px;box-shadow:0 6px 18px rgba(16,40,36,.07)}
h1{font-size:20px;margin:0 0 10px}b,code{color:#0b7a6b}code{font-size:20px;letter-spacing:1px}
button{font:inherit;background:#0b7a6b;color:#fff;border:0;border-radius:8px;padding:12px 16px;font-weight:600;cursor:pointer}
p{margin:8px 0}.m{color:#5d7570;font-size:13px}</style></head><body><main>${inner}</main></body></html>`;
}

async function findReq(id: string, t: string) {
  if (!id || !t || !ADMIN_TOKEN) return null;
  const rows = await rest(
    "code_requests?select=*&id=eq." + encodeURIComponent(id) + "&token=eq." + encodeURIComponent(t),
  );
  return Array.isArray(rows) ? rows[0] || null : null;
}

async function onRequest(body: any, url: URL) {
  const email = String(body.email || "").trim().toLowerCase();
  const plan = String(body.plan || "mois");
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return json({ ok: false, error: "E-mail invalide." }, 400);
  const days = PLANS[plan] ?? Math.round(+body.days || 0);
  if (!days || days < 1 || days > 3650) return json({ ok: false, error: "Durée invalide." }, 400);
  if (!ADMIN_EMAIL || !ADMIN_TOKEN) return json({ ok: false, error: "La fonction n’est pas configurée (ADMIN_EMAIL, ADMIN_TOKEN)." }, 500);

  const since = new Date(Date.now() - 864e5).toISOString();
  const recent = await rest(
    "code_requests?select=id&email=eq." + encodeURIComponent(email) + "&created_at=gte." + since,
  );
  if (Array.isArray(recent) && recent.length >= 3) {
    return json({ ok: false, error: "Trop de demandes pour cet e-mail. Réessayez demain." }, 429);
  }

  const token = newToken();
  const rows = await rest("code_requests", {
    method: "POST",
    body: JSON.stringify({ email, plan: plan in PLANS ? plan : "perso", days, token }),
  });
  const row = Array.isArray(rows) ? rows[0] : rows;
  const label = planLabel(plan, days);
  const link = url.origin + url.pathname + "?send=" + encodeURIComponent(row.id) + "&t=" + token;

  await mail(
    ADMIN_EMAIL,
    "MEDLAB : demande de code - " + email + " (" + label + ")",
    `<h2>Demande de code MEDLAB</h2>
<p><b>E-mail du client :</b> ${esc(email)}<br><b>Abonnement :</b> ${esc(label)}</p>
<p><a href="${esc(link)}" style="display:inline-block;background:#0b7a6b;color:#fff;padding:12px 16px;border-radius:8px;text-decoration:none;font-weight:600">Ouvrir la page du code</a></p>
<p class="m">Vérifiez le paiement. Le bouton sur la page crée le code et l’envoie au client.</p>`,
  );

  try {
    await mail(
      email,
      "MEDLAB : votre demande de code est reçue",
      `<h2>Demande reçue</h2>
<p>Votre code MEDLAB pour <b>${esc(label)}</b> arrive à cette adresse après le paiement.</p>
<p>Pour payer ou poser une question, écrivez sur WhatsApp : <b>${esc(PHONE)}</b>.</p>
<p class="m">Ensuite, ouvrez MEDLAB, appuyez sur « Créer un nouveau laboratoire », et entrez le code dans le champ « Code d’inscription ».</p>`,
    );
  } catch (_e) {
    // Le service est deja prevenu : on ne bloque pas la demande.
  }

  return json({ ok: true });
}

async function onSend(body: any) {
  const row = await findReq(String(body.id || ""), String(body.t || ""));
  if (!row) return html(page("Lien invalide", "<h1>Lien invalide</h1><p>Ce lien ne marche pas.</p>"), 404);
  if (row.sent_at && row.code) {
    return html(page("Déjà envoyé", `<h1>Code déjà envoyé</h1><p>${esc(row.email)} a reçu <code>${esc(row.code)}</code>.</p>`));
  }
  if (!ADMIN_TOKEN) return html(page("Erreur", "<h1>Erreur</h1><p>ADMIN_TOKEN manque.</p>"), 500);

  const code = newCode();
  await rest("codes", {
    method: "POST",
    body: JSON.stringify({ code, plan: row.plan, days: row.days, note: row.email }),
  });
  await rest("code_requests?id=eq." + encodeURIComponent(row.id), {
    method: "PATCH",
    body: JSON.stringify({ sent_at: new Date().toISOString(), code }),
  });
  await mail(
    row.email,
    "MEDLAB : votre code est " + code,
    `<h2>Votre code MEDLAB</h2>
<p>Abonnement : <b>${esc(planLabel(row.plan, row.days))}</b></p>
<p style="font-size:26px;font-weight:700;letter-spacing:2px;color:#0b7a6b;margin:14px 0">${esc(code)}</p>
<p>Ouvrez MEDLAB, appuyez sur « Créer un nouveau laboratoire », puis entrez ce code dans le champ « Code d’inscription ». Le code n’est demandé qu’à la création du laboratoire, plus à la connexion.</p>
<p class="m">Le code se lie à un seul laboratoire et sert une seule fois. Il prolonge l’abonnement en cours.</p>`,
  );
  return html(
    page("Code envoyé", `<h1>Code envoyé</h1><p>${esc(row.email)} a reçu <code>${esc(code)}</code>.</p><p class="m">${esc(planLabel(row.plan, row.days))}</p>`),
  );
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });

  try {
    if (req.method === "GET") {
      const id = url.searchParams.get("send") || "";
      const t = url.searchParams.get("t") || "";
      if (id && t) {
        const row = await findReq(id, t);
        if (!row) return html(page("Lien invalide", "<h1>Lien invalide</h1><p>Ce lien ne marche pas.</p>"), 404);
        if (row.sent_at && row.code) {
          return html(page("Déjà envoyé", `<h1>Code déjà envoyé</h1><p>${esc(row.email)} a reçu <code>${esc(row.code)}</code>.</p>`));
        }
        return html(
          page(
            "Envoyer le code",
            `<h1>Envoyer un code</h1>
<p>E-mail : <b>${esc(row.email)}</b><br>Abonnement : <b>${esc(planLabel(row.plan, row.days))}</b><br>Demandé le : ${esc(new Date(row.created_at).toLocaleString("fr-FR"))}</p>
<form method="post">
<input type="hidden" name="action" value="send"><input type="hidden" name="id" value="${esc(row.id)}"><input type="hidden" name="t" value="${esc(row.token)}">
<button type="submit">Envoyer le code par e-mail</button>
</form>
<p class="m">Vérifiez le paiement avant d’envoyer.</p>`,
          ),
        );
      }
      return html(page("MEDLAB", `<h1>Service des codes MEDLAB</h1><p class="m">Cette page sert à envoyer les codes d’abonnement. Ouvrez le lien reçu par e-mail.</p>`));
    }

    if (req.method !== "POST") return json({ ok: false, error: "Méthode non permise." }, 405);

    const type = req.headers.get("content-type") || "";
    let body: any = {};
    if (type.includes("application/x-www-form-urlencoded")) {
      body = Object.fromEntries(new URLSearchParams(await req.text()));
    } else {
      try {
        body = await req.json();
      } catch {
        body = {};
      }
    }

    if (body.action === "send") return await onSend(body);
    return await onRequest(body, url);
  } catch (e) {
    const msg = String((e as Error)?.message || e);
    if (req.method === "GET") return html(page("Erreur", "<h1>Erreur</h1><p>" + esc(msg) + "</p>"), 500);
    return json({ ok: false, error: msg }, 500);
  }
});
