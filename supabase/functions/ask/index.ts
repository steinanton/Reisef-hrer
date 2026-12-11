// Edge Function „ask“: Sprachchat während der Fahrt.
// Die App schickt die (auf dem iPhone erkannte) Frage, die gerade laufende bzw. letzte Geschichte
// und den Standort. Claude antwortet kurz und gesprochen, ElevenLabs vertont die Antwort (schnelles Modell).
//
// „Erzähl mir mehr“: { more: true, story_id } – holt den Quellartikel dazu und erzählt ausführlicher weiter.
// Anfrage:  { question, story_id?, heard_ids?: string[], lat?, lon?, course?, speed_kmh?, history?: [{ role: "user"|"assistant", text }], voice?: boolean }
// Antwort:  { answer, audio_b64?, ms }
// Schutz: Header "x-pipeline-token" = Secret PIPELINE_TOKEN. Kostendeckel gemeinsam mit der Pipeline (_shared/budget.ts).

import Anthropic from "npm:@anthropic-ai/sdk@1.17.0";
import { createClient } from "npm:@supabase/supabase-js@2.120.0";
import { TTS_VOICE } from "../_shared/tts.ts";
import { placesAround } from "../_shared/wikipedia.ts";
import { BudgetError, guardLlmBudget } from "../_shared/budget.ts";

const CHAT_MODEL = Deno.env.get("CHAT_MODEL") ?? "claude-opus-5-5";
// Gleiche Klangfarbe wie die Geschichten (v4), in der schnelleren Turbo-Variante.
const CHAT_TTS_MODEL = Deno.env.get("CHAT_TTS_MODEL") ?? "eleven_v4_turbo";
const TTS_CHARS_PER_DAY = Number(Deno.env.get("TTS_CHARS_PER_DAY") ?? 15_000);

const SYSTEM = `Du bist die Stimme eines Audio-Reiseführers im Auto. Der Fahrer hat gerade eine Geschichte über einen Ort an seiner Strecke gehört und stellt eine Rückfrage per Sprache.
Antworte auf Deutsch, gesprochen, in zwei bis vier kurzen Sätzen. Keine Aufzählungen, keine Klammern, keine Abkürzungen, keine Markdown-Zeichen: alles wird vorgelesen.
Stütze dich auf die Geschichte und dein Wissen. Wenn du etwas nicht sicher weißt, sag das ehrlich, statt zu raten. Erfinde keine Zahlen, Namen oder Daten.
Der Fahrer soll sich auf die Straße konzentrieren: keine Rückfragen, außer die Frage ist wirklich unverständlich. Keine Wegbeschreibungen, für Navigation ist die Navi-App da.
Die Frage stammt aus einer Spracherkennung und kann Hörfehler enthalten; deute sie wohlwollend.
Du kannst eine der fertigen Geschichten aus dem Kontext abspielen lassen: Schreib dafür ganz am Ende deiner Antwort in eine eigene Zeile [SPIELE:<id>] mit der id aus der Liste. Tu das nur, wenn der Fahrer es will (zum Beispiel „ja“ auf dein Angebot oder „erzähl mir die Geschichte“), und sag dann nur kurz, dass sie gleich kommt. Biete nie an, etwas abzuspielen, das nicht in dieser Liste steht.
Fragt der Fahrer allgemein, was es hier noch Spannendes gibt: Erzähle zuerst etwas Neues aus <umgebung>, das in keiner der fertigen Geschichten vorkommt, also eine echte Entdeckung mit einem überraschenden Detail. Geschichten unter „schon gehört“ hat der Fahrer bereits gehört: erzähle sie nicht nach und biete sie nicht an; erwähne sie höchstens, wenn er ausdrücklich danach fragt. Geschichten unter „noch nicht gehört“ erzählst du nicht selbst nach, sondern teaserst eine davon in einem Satz an und fragst, ob du sie abspielen sollst.
Fragt der Fahrer nach etwas, das er gerade sieht („was ist das da rechts“, „der Berg vor mir“), nutze die Liste <umgebung>: Sie nennt Orte mit Wikipedia-Artikel und wo sie von ihm aus liegen (rechts, links, vorne, hinten, Entfernung). Nimm den plausibelsten Treffer: nahe und große Dinge wie Berge, Seen, Burgen, Kirchen, Orte zuerst. Nenne ihn und erzähl etwas Interessantes dazu. Ist es unklar, nenne die zwei wahrscheinlichsten und sag, dass du es nicht sicher weißt.`;

const MORE = `Der Fahrer hat „Erzähl mir mehr“ gedrückt. Hol jetzt weiter aus: Erzähle die Geschichte fort und gib mehr Zusammenhang, also Vorgeschichte, Hintergründe, was danach geschah und was davon heute noch zu sehen ist.
Wiederhole nicht, was in der Geschichte schon erzählt wurde. Erzähle lebendig und anschaulich wie ein guter Reiseführer, in etwa acht bis zwölf Sätzen (rund 150 bis 200 Wörter), ohne Aufzählungen.
Stütze dich auf den Quellartikel. Was dort nicht steht und du nicht sicher weißt, lässt du weg.`;

/** Klartext des Wikipedia-Artikels zu einer Quell-URL (de.wikipedia.org/wiki/Titel), gekürzt. */
async function sourceArticle(url: string): Promise<string | null> {
  const m = url.match(/^https?:\/\/(\w+)\.wikipedia\.org\/wiki\/([^#?]+)/);
  if (!m) return null;
  const api = new URL(`https://${m[1]}.wikipedia.org/w/api.php`);
  for (const [k, v] of Object.entries({ action: "query", format: "json", formatversion: "2", prop: "extracts",
    explaintext: "1", exsectionformat: "plain", redirects: "1", titles: decodeURIComponent(m[2]) })) api.searchParams.set(k, v);
  const res = await fetch(api, { headers: { "User-Agent": "ReisefuehrerPrototyp/0.1 (private Testinstallation)" } });
  if (!res.ok) return null;
  let text: string = (await res.json())?.query?.pages?.[0]?.extract ?? "";
  const cut = text.search(/\n(Literatur|Weblinks|Einzelnachweise|Anmerkungen|Quellen)\n/);
  if (cut > 0) text = text.slice(0, cut);
  return text ? text.slice(0, 15_000) : null;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST erwartet" }, 405);
  const token = Deno.env.get("PIPELINE_TOKEN");
  if (!token || req.headers.get("x-pipeline-token") !== token) return json({ error: "nicht berechtigt" }, 401);
  if (!Deno.env.get("ANTHROPIC_API_KEY")) return json({ error: "Anthropic-Schlüssel fehlt auf dem Server" }, 503);

  let body: any;
  try { body = await req.json(); } catch { return json({ error: "JSON erwartet" }, 400); }
  const more = body.more === true;
  const question = (String(body.question ?? "").trim() || (more ? "Erzähl mir mehr darüber." : "")).slice(0, 500);
  if (!question) return json({ error: "Frage fehlt" }, 400);

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  const t0 = Date.now();
  const since = new Date(Date.now() - 24 * 3600_000).toISOString();
  try {
    await guardLlmBudget(db);   // gemeinsamer Deckel mit der Pipeline
  } catch (e) {
    if (e instanceof BudgetError) return json({ error: e.message }, 429);
    throw e;
  }

  // Kontext: die Geschichte, um die es geht, und was sonst in der Nähe erzählt wird.
  let context = "";
  if (typeof body.story_id === "string") {
    const { data: s } = await db.from("stories").select("title, body, source_url, places(name)").eq("id", body.story_id).maybeSingle();
    if (s) {
      context += `<geschichte titel="${s.title}" ort="${(s as any).places?.name ?? ""}">\n${s.body}\n</geschichte>\n`;
      if (s.source_url) context += `Quelle der Geschichte: ${s.source_url}\n`;
      if (more && s.source_url) {
        const article = await sourceArticle(s.source_url).catch(() => null);
        if (article) context += `<quellartikel>\n${article}\n</quellartikel>\n`;
      }
    }
  }
  const lat = Number(body.lat), lon = Number(body.lon);
  if (Number.isFinite(lat) && Number.isFinite(lon)) {
    context += `Standort des Autos: ${lat.toFixed(4)}, ${lon.toFixed(4)}\n`;
    const course = Number(body.course);
    const hasCourse = Number.isFinite(course) && course >= 0;
    if (hasCourse) {
      context += `Fahrtrichtung: ${Math.round(course)} Grad (${himmelsrichtung(course)})` +
        (Number.isFinite(Number(body.speed_kmh)) ? `, ${Math.round(Number(body.speed_kmh))} km/h` : "") + "\n";
    } else {
      context += "Fahrtrichtung unbekannt (steht oder fährt langsam); Seiten nur als Himmelsrichtung.\n";
    }
    try {
      const around = await placesAround(lat, lon, 8000);
      const rows = around.map((p) => {
        const d = distM(lat, lon, p.lat, p.lon);
        const b = bearing(lat, lon, p.lat, p.lon);
        return { p, d, rel: hasCourse ? norm(b - course) : 0, b };
      })
        // Was man gerade sehen kann: nicht weit hinten, eher größere Artikel zuerst.
        .filter((x) => !hasCourse || Math.abs(x.rel) <= 135 || x.d < 800)
        .sort((a, b) => (a.d / 1000 - Math.log10(a.p.length + 10)) - (b.d / 1000 - Math.log10(b.p.length + 10)))
        .slice(0, 30);
      if (rows.length) {
        context += "<umgebung>\n" + rows.map((x) =>
          `${x.p.title}${x.p.description ? ` (${x.p.description})` : ""}: ${hasCourse ? seite(x.rel) : `Richtung ${himmelsrichtung(x.b)}`}, ${(x.d / 1000).toFixed(1).replace(".", ",")} km`
        ).join("\n") + "\n</umgebung>\n";
      }
    } catch (e) {
      console.error("Wikipedia", String(e).slice(0, 200));
    }
    // Fertige Geschichten in der Nähe, getrennt nach gehört / noch nicht gehört (die App schickt heard_ids).
    const heard = new Set<string>(Array.isArray(body.heard_ids) ? body.heard_ids.map((x: unknown) => String(x).toLowerCase()) : []);
    const { data: near } = await db.rpc("pipeline_stories_near", { p_lat: lat, p_lon: lon, p_radius_m: 15000 });
    if (near?.length) {
      const ready = near.filter((n: any) => n.status === "published");
      const fresh = ready.filter((n: any) => !heard.has(String(n.story_id).toLowerCase())).slice(0, 10);
      const old = ready.filter((n: any) => heard.has(String(n.story_id).toLowerCase())).slice(0, 15);
      if (fresh.length) {
        context += `Fertige Geschichten in der Nähe, noch nicht gehört (die App kann sie abspielen):\n` +
          fresh.map((n: any) => `[${n.story_id}] ${n.title} (${n.place_name})${n.hook ? `: ${n.hook}` : ""}`).join("\n") + "\n";
      }
      if (old.length) {
        context += `Schon gehört (nicht nacherzählen, nicht anbieten):\n` +
          old.map((n: any) => `${n.title} (${n.place_name})`).join("\n") + "\n";
      }
    }
  }

  const messages: Anthropic.Beta.Messages.BetaMessageParam[] = [];
  const history = Array.isArray(body.history) ? body.history.slice(-6) : [];
  for (const h of history) {
    if ((h?.role === "user" || h?.role === "assistant") && typeof h.text === "string" && h.text.trim()) {
      messages.push({ role: h.role, content: h.text.slice(0, 1500) });
    }
  }
  // Erste Nachricht muss vom Nutzer kommen; Kontext hängt an der aktuellen Frage.
  while (messages.length && messages[0].role !== "user") messages.shift();
  if (messages.length && messages[messages.length - 1].role === "user") messages.pop();
  messages.push({ role: "user", content: `${context ? `<kontext>\n${context}</kontext>\n\n` : ""}Frage des Fahrers: ${question}` });

  let answer: string;
  try {
    const client = new Anthropic();
    const res = await client.beta.messages.create({
      model: CHAT_MODEL,
      max_tokens: more ? 4000 : 2000,
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      output_config: { effort: "low" },
      system: more ? SYSTEM + "\n\n" + MORE : SYSTEM,
      messages,
    });
    if (res.stop_reason === "refusal") {
      answer = "Dazu kann ich leider nichts sagen.";
    } else {
      answer = res.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("").trim();
    }
    await db.from("generation_log").insert({
      kind: "llm", input_tokens: res.usage.input_tokens, output_tokens: res.usage.output_tokens,
      ms: Date.now() - t0, detail: { step: "chat", model: CHAT_MODEL },
    });
  } catch (e) {
    if (e instanceof Anthropic.RateLimitError) return json({ error: "Gerade zu viele Anfragen, bitte gleich nochmal" }, 429);
    if (e instanceof Anthropic.APIError) return json({ error: `Claude: ${e.status ?? ""} ${e.message}`.trim() }, 502);
    throw e;
  }
  // Abspiel-Wunsch herauslösen, damit er nicht vorgelesen wird.
  let play_story_id: string | undefined;
  answer = answer.replace(/\[SPIELE:\s*([0-9a-f-]{36})\s*\]/i, (_m, id) => { play_story_id = id; return ""; }).trim();
  if (!answer) answer = play_story_id ? "Gern, hier kommt sie." : "Das habe ich leider nicht verstanden.";

  // Vertonen (schnelles Modell, nicht gecacht: jede Antwort ist einmalig).
  let audio_b64: string | undefined;
  const key = Deno.env.get("ELEVENLABS_API_KEY");
  if (body.voice !== false && key) {
    const { data: used } = await db.from("generation_log").select("chars").eq("kind", "tts").gte("created_at", since);
    const spent = (used ?? []).reduce((a: number, r: any) => a + (r.chars ?? 0), 0);
    if (spent + answer.length <= TTS_CHARS_PER_DAY) {
      const t1 = Date.now();
      const r = await fetch(`https://api.elevenlabs.io/v1/text-to-speech/${TTS_VOICE}?output_format=mp3_44100_128`, {
        method: "POST",
        headers: { "xi-api-key": key, "Content-Type": "application/json", Accept: "audio/mpeg" },
        body: JSON.stringify({ text: answer, model_id: CHAT_TTS_MODEL }),
      });
      if (r.ok) {
        const bytes = new Uint8Array(await r.arrayBuffer());
        audio_b64 = btoa(Array.from(bytes, (b) => String.fromCharCode(b)).join(""));
        await db.from("generation_log").insert({
          kind: "tts", chars: answer.length, ms: Date.now() - t1, detail: { step: "chat", model: CHAT_TTS_MODEL },
        });
      } else {
        console.error("ElevenLabs", r.status, (await r.text()).slice(0, 200));
      }
    }
  }
  return json({ answer, audio_b64, play_story_id, ms: Date.now() - t0 });
});

function distM(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const R = 6371000, r = Math.PI / 180;
  const h = Math.sin((lat2 - lat1) * r / 2) ** 2 + Math.cos(lat1 * r) * Math.cos(lat2 * r) * Math.sin((lon2 - lon1) * r / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}
function bearing(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const r = Math.PI / 180, y = Math.sin((lon2 - lon1) * r) * Math.cos(lat2 * r);
  const x = Math.cos(lat1 * r) * Math.sin(lat2 * r) - Math.sin(lat1 * r) * Math.cos(lat2 * r) * Math.cos((lon2 - lon1) * r);
  return (Math.atan2(y, x) / r + 360) % 360;
}
/** Winkel auf −180…180 (negativ = links). */
function norm(a: number): number { return ((a % 360) + 540) % 360 - 180; }
function seite(rel: number): string {
  const a = Math.abs(rel), s = rel < 0 ? "links" : "rechts";
  if (a < 20) return "genau vorne";
  if (a < 60) return `halb ${s} vorne`;
  if (a < 120) return s;
  if (a < 160) return `halb ${s} hinten`;
  return "hinten";
}
function himmelsrichtung(c: number): string {
  return ["Norden", "Nordosten", "Osten", "Südosten", "Süden", "Südwesten", "Westen", "Nordwesten"][Math.round(c / 45) % 8];
}

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json; charset=utf-8" } });
}
