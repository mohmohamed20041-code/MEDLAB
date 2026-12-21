// Bot WhatsApp MEDLAB — Supabase Edge Function.
// Secrets à mettre dans Supabase (Edge Functions → Secrets) :
//   WA_TOKEN       = jeton permanent de l'app Meta (WhatsApp)
//   WA_PHONE_ID    = identifiant du numéro WhatsApp Business
//   VERIFY_TOKEN   = un mot secret de votre choix (le même dans Meta → Webhook)
//   ADMIN_PHONE    = votre numéro à vous, sans "+" (ex. 213540630996)
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont déjà fournis par Supabase.

const WA = Deno.env.get("WA_TOKEN") || "";
const PH = Deno.env.get("WA_PHONE_ID") || "";
const VT = Deno.env.get("VERIFY_TOKEN") || "medlab";
const ADMIN = (Deno.env.get("ADMIN_PHONE") || "").replace(/\D/g, "");
const SB = Deno.env.get("SUPABASE_URL") || "";
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";

const H = { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" };
const A = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

function genCode() {
  const b = crypto.getRandomValues(new Uint8Array(8));
  let s = "";
  for (const x of b) s += A[x % A.length];
  return "MED-" + s.slice(0, 4) + "-" + s.slice(4);
}

async function send(to: string, text: string) {
  const r = await fetch(`https://graph.facebook.com/v20.0/${PH}/messages`, {
    method: "POST",
    headers: { Authorization: `Bearer ${WA}`, "Content-Type": "application/json" },
    body: JSON.stringify({ messaging_product: "whatsapp", to, text: { body: text } }),
  });
  if (!r.ok) console.error("send", await r.text());
}

async function newCode(plan: string, days: number, note: string) {
  for (let i = 0; i < 5; i++) {
    const code = genCode();
    const r = await fetch(`${SB}/rest/v1/codes`, {
      method: "POST",
      headers: { ...H, Prefer: "return=minimal" },
      body: JSON.stringify({ code, plan, days, note }),
    });
    if (r.ok) return code;
    if (r.status !== 409) throw new Error(await r.text());
  }
  throw new Error("Génération impossible");
}

async function listCodes() {
  const r = await fetch(`${SB}/rest/v1/codes?select=code,plan,days,used_by&order=created_at.desc&limit=10`, { headers: H });
  const a = await r.json();
  if (!Array.isArray(a)) return "Erreur de lecture.";
  if (!a.length) return "Aucun code pour le moment.";
  return a.map((c) => `${c.code} — ${c.plan}, ${c.days} j, ${c.used_by ? "utilisé" : "libre"}`).join("\n");
}

const HELP_ADMIN =
  "Commandes :\n• mois → code 30 jours\n• an → code 365 jours\n• 45 → code sur mesure de 45 jours\n• liste → les 10 derniers codes";

const HELP_CLIENT =
  "Bonjour et bienvenue chez MEDLAB 👋\n" +
  "Abonnement : 1 mois ou 1 an.\n" +
  "Répondez « mois » ou « an ». Après le paiement, vous recevez votre code ici.\n" +
  "Entrez ce code à la connexion de l’application MEDLAB.";

function parse(t: string): { plan: string; days: number } | null {
  if (/^(mois|1 mois|month)$/.test(t)) return { plan: "mois", days: 30 };
  if (/^(an|annee|année|1 an|year)$/.test(t)) return { plan: "an", days: 365 };
  const m = t.match(/^(\d{1,4})$/);
  if (m) {
    const d = parseInt(m[1], 10);
    if (d >= 1 && d <= 3650) return { plan: "perso", days: d };
  }
  return null;
}

Deno.serve(async (req) => {
  if (req.method === "GET") {
    const u = new URL(req.url);
    if (u.searchParams.get("hub.verify_token") === VT) return new Response(u.searchParams.get("hub.challenge") || "", { status: 200 });
    return new Response("mauvais jeton", { status: 403 });
  }
  if (req.method !== "POST") return new Response("ok");

  let body: any = {};
  try { body = await req.json(); } catch { return new Response("ok"); }

  try {
    const msg = body?.entry?.[0]?.changes?.[0]?.value?.messages?.[0];
    if (msg && msg.type === "text") {
      const from = String(msg.from);
      const txt = String(msg.text.body || "").trim().toLowerCase();
      const isAdmin = !!ADMIN && from === ADMIN;

      if (!isAdmin) {
        await send(from, HELP_CLIENT);
      } else if (/^(liste|list)$/.test(txt)) {
        await send(from, await listCodes());
      } else {
        const p = parse(txt);
        if (!p) {
          await send(from, HELP_ADMIN);
        } else {
          const code = await newCode(p.plan, p.days, `bot ${from}`);
          const label = p.plan === "an" ? "1 an (365 jours)" : p.plan === "mois" ? "1 mois (30 jours)" : `sur mesure (${p.days} jours)`;
          await send(from, `Code prêt ✅\n${code}\nAbonnement : ${label}\nEnvoyez-le au client. Il l’entre à la connexion.`);
        }
      }
    }
  } catch (e) {
    console.error("bot", e);
  }
  return new Response("ok");
});
