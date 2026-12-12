// Edge Function „cues“: erzeugt einmalig die kurzen Richtungsansagen („Schau mal nach rechts.“)
// mit derselben Stimme wie die Geschichten und legt sie im Bucket audio unter cues/<schlüssel>.mp3 ab.
// Die App spielt sie vor Geschichten, deren Ort sie relativ zur Fahrtrichtung bestimmen kann.
//
// Aufruf: POST mit Header x-pipeline-token, Körper {} (nur fehlende erzeugen) oder {"force": true}.
// Antwort: { created: [...], skipped: [...], chars }

import { createClient } from "npm:@supabase/supabase-js@2.120.0";
import { synthesize } from "../_shared/tts.ts";

const ZAHL = ["", "einen", "zwei", "drei", "vier", "fünf", "sechs"];

/** Schlüssel → Text. Die App kennt dieselben Schlüssel (CueKey in TripController). */
export function cueTexts(): Record<string, string> {
  const t: Record<string, string> = {
    "voraus-nah": "Direkt vor dir.",
  };
  for (const [key, wort, Wort] of [["rechts", "rechts", "Rechts"], ["links", "links", "Links"]]) {
    t[`${key}-nah`] = `Schau mal nach ${wort}.`;
    t[`${key}-hinten`] = `Eben ${wort} hinter dir.`;
    for (let n = 1; n <= 6; n++) t[`${key}-${n}`] = `${Wort} von dir, etwa ${ZAHL[n]} Kilometer entfernt.`;
  }
  for (let n = 1; n <= 6; n++) t[`voraus-${n}`] = `Vor dir, etwa ${ZAHL[n]} Kilometer entfernt.`;
  // Ferne Wahrzeichen (über 6,5 km): nur die Himmelsrichtung.
  for (const [key, wort] of [["norden", "Norden"], ["nordosten", "Nordosten"], ["osten", "Osten"], ["suedosten", "Südosten"],
    ["sueden", "Süden"], ["suedwesten", "Südwesten"], ["westen", "Westen"], ["nordwesten", "Nordwesten"]]) {
    t[`fern-${key}`] = `In der Ferne, Richtung ${wort}.`;
  }
  return t;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST erwartet" }, 405);
  const token = Deno.env.get("PIPELINE_TOKEN");
  if (!token || req.headers.get("x-pipeline-token") !== token) return json({ error: "nicht berechtigt" }, 401);
  const body = await req.json().catch(() => ({}));
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  const { data: existing } = await db.storage.from("audio").list("cues", { limit: 200 });
  const have = new Set((existing ?? []).map((f) => f.name));
  const created: string[] = [], skipped: string[] = [];
  let chars = 0;
  for (const [key, text] of Object.entries(cueTexts())) {
    if (!body.force && have.has(`${key}.mp3`)) { skipped.push(key); continue; }
    const { mp3 } = await synthesize(text);
    const { error } = await db.storage.from("audio").upload(`cues/${key}.mp3`, mp3, {
      contentType: "audio/mpeg", upsert: true,
    });
    if (error) return json({ error: `Upload ${key}: ${error.message}`, created }, 500);
    await db.from("generation_log").insert({ kind: "tts", chars: text.length, detail: { step: "cue", key } });
    created.push(key); chars += text.length;
  }
  return json({ created, skipped, chars });
});

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json; charset=utf-8" } });
}
