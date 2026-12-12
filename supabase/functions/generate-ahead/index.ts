// Edge Function „generate-ahead“: erzeugt während der Fahrt Geschichten für Orte voraus.
//
// Ablauf je Aufruf (die App ruft etwa alle 3 km):
//  1. Vorlauf bestimmen (6–20 km je nach Tempo) und die Suchzellen auf dieser Strecke.
//  2. Noch nicht abgesuchte Zellen: Wikipedia-Orte holen, Claude wählt streng die wenigen mit Story-Potenzial (Triage).
//  3. Kandidaten vor dem Fahrzeug, nächste zuerst: Artikel lesen, Claude urteilt und schreibt (oder lehnt ab).
//  4. Gute Geschichten mit ElevenLabs vertonen, MP3 unter ihrem Inhalts-Hash speichern, Auslösekreis anlegen.
//  Alles wird gecacht: abgesuchte Zellen, Absagen, Texte, Audio. Spätere Fahrer bekommen es sofort.
//
// Modi (Feld "mode" im JSON):
//  - "ahead"  (Standard)  { lat, lon, course?, speed_kmh?, dry_run?, max_new?, refill? }
//    refill: Die App hat auf diesem Abschnitt (fast) alles gehört. Gibt es voraus keine offenen Kandidaten,
//    holt eine zweite Triage-Runde aus den übersprungenen Orten der schon abgesuchten Zellen weitere Kandidaten.
//  - "import"             { stories: ImportStory[], voice?: boolean }   von außen geschriebene Texte übernehmen
//  - "voice"              { candidate_ids: string[] }                    Entwürfe vertonen und veröffentlichen
//
// Schutz: Header "x-pipeline-token" muss dem Secret PIPELINE_TOKEN entsprechen.

import { createClient, SupabaseClient } from "npm:@supabase/supabase-js@2.120.0";
import { guardLlmBudget } from "../_shared/budget.ts";
import { cellCenter, cellOf, cellSearchRadius, distance } from "../_shared/geo.ts";
import { planLookahead, Position, rankCandidates, triggerRadius } from "../_shared/plan.ts";
import { articleText, placesAround } from "../_shared/wikipedia.ts";
import { LLM_MODEL, StoryDraft, TAGS, triage, Usage, writeStory } from "../_shared/writer.ts";
import { audioHash, synthesize, TTS_MODEL, TTS_VOICE } from "../_shared/tts.ts";

const MIN_SCORE = Number(Deno.env.get("MIN_SCORE") ?? 7);
const TTS_CHARS_PER_DAY = Number(Deno.env.get("TTS_CHARS_PER_DAY") ?? 15_000);
const MAX_CELLS_PER_CALL = 4;
const SOURCE = "wikipedia-de";

type DB = SupabaseClient;
interface Outcome { candidate: string; title: string; status: string; score?: number; reason?: string; story?: Partial<StoryDraft> }

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST erwartet" }, 405);
  const token = Deno.env.get("PIPELINE_TOKEN");
  if (!token || req.headers.get("x-pipeline-token") !== token) return json({ error: "nicht berechtigt" }, 401);

  let body: any;
  try { body = await req.json(); } catch { return json({ error: "JSON erwartet" }, 400); }

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  const t0 = Date.now();
  try {
    const mode = body.mode ?? "ahead";
    const result = mode === "import" ? await runImport(db, body)
      : mode === "voice" ? await runVoice(db, body)
      : await runAhead(db, body);
    return json({ ...result, ms: Date.now() - t0 });
  } catch (e) {
    console.error(e);
    await log(db, "error", { detail: { message: String(e) } });
    return json({ error: String((e as Error).message ?? e), ms: Date.now() - t0 }, 500);
  }
});

// ---------------------------------------------------------------------------------------------

async function runAhead(db: DB, body: any) {
  const pos: Position = { lat: Number(body.lat), lon: Number(body.lon), course: num(body.course), speed_kmh: num(body.speed_kmh) };
  if (!Number.isFinite(pos.lat) || !Number.isFinite(pos.lon)) throw new Error("lat/lon fehlen");
  const dryRun = body.dry_run === true;
  const maxNew = Math.max(0, Math.min(4, Number(body.max_new ?? 3)));
  const la = planLookahead(pos);

  // 1+2: Zellen absuchen
  const { data: done, error } = await db.from("scan_cells").select("cell").in("cell", la.cells);
  if (error) throw error;
  const doneSet = new Set((done ?? []).map((r) => r.cell));
  // nächstgelegene Zellen zuerst
  const todo = la.cells.filter((c) => !doneSet.has(c))
    .sort((a, b) => distance(la.start, cellCenter(a)) - distance(la.start, cellCenter(b)))
    .slice(0, MAX_CELLS_PER_CALL);
  const scans = await Promise.allSettled(todo.map((c) => scanCell(db, c)));
  const scanErrors = scans.flatMap((s) => (s.status === "rejected" ? [String(s.reason)] : []));

  // 3+4: Kandidaten voraus
  const mid = la.length ? { lat: (la.start.lat + la.end.lat) / 2, lon: (la.start.lon + la.end.lon) / 2 } : la.start;
  const { data: near, error: e2 } = await db.rpc("pipeline_candidates_near", {
    p_lat: mid.lat, p_lon: mid.lon, p_radius_m: la.length / 2 + 8_000,
  });
  if (e2) throw e2;
  const wanted = dryRun ? ["shortlisted"] : ["shortlisted", "drafted"];
  let ranked = rankCandidates((near ?? []).filter((c: any) => wanted.includes(c.status)), la);

  // Nachlegen für schon gefahrene, durchgehörte Strecken.
  let refilled = 0;
  if (body.refill === true && ranked.length === 0) {
    const cells = la.cells.filter((c) => doneSet.has(c))
      .sort((a, b) => distance(la.start, cellCenter(a)) - distance(la.start, cellCenter(b)));
    for (const cell of cells) {
      refilled += await refillCell(db, cell);
      if (refilled > 0) break;   // eine Zelle je Aufruf reicht, die nächste folgt beim nächsten Aufruf
    }
    if (refilled > 0) {
      const { data: again, error: e5 } = await db.rpc("pipeline_candidates_near", {
        p_lat: mid.lat, p_lon: mid.lon, p_radius_m: la.length / 2 + 8_000,
      });
      if (e5) throw e5;
      ranked = rankCandidates((again ?? []).filter((c: any) => wanted.includes(c.status)), la);
    }
  }
  const pick = ranked.slice(0, maxNew);

  const { data: claimed, error: e3 } = await db.rpc("pipeline_claim", {
    p_ids: pick.map((r) => r.c.id), p_statuses: wanted,
  });
  if (e3) throw e3;
  const claimedIds = new Set((claimed ?? []).map((c: any) => c.id));
  const outcomes = await Promise.all(
    pick.filter((r) => claimedIds.has(r.c.id)).map((r) => {
      const prevStatus = r.c.status;
      return prevStatus === "drafted"
        ? voiceCandidate(db, r.c.id)
        : processCandidate(db, r.c, r.off, dryRun);
    }),
  );

  return {
    lookahead_km: Math.round(la.length / 100) / 10,
    cells: { total: la.cells.length, scanned_now: todo.length, errors: scanErrors },
    waiting: Math.max(0, ranked.length - pick.length),
    refilled,
    outcomes,
    new_stories: outcomes.filter((o) => o.status === "done").length,
  };
}

/** Zweite Triage-Runde: aus den beim ersten Mal übersprungenen Orten einer Zelle die besten übrigen wählen.
 *  Jeder Ort kommt höchstens einmal in diese Runde (reason wird gesetzt). Gibt die Zahl neuer Kandidaten zurück. */
async function refillCell(db: DB, cell: string): Promise<number> {
  const { data: rest, error } = await db.from("place_candidates").select("id, source_id, title, description")
    .eq("cell", cell).eq("status", "skipped").is("reason", null).limit(80);
  if (error) throw error;
  if (!rest?.length) return 0;
  await guardLlm(db);
  const c = cellCenter(cell);
  const { data: existing } = await db.rpc("pipeline_stories_near", { p_lat: c.lat, p_lon: c.lon, p_radius_m: 10_000 });
  const res = await triage(
    rest.map((f) => ({ id: f.id, title: f.title, description: f.description ?? "", length: 0 })),
    (existing ?? []).map((s: any) => `${s.title} (${s.place_name})`),
    3,
    true,
  );
  await logLlm(db, "triage", res.usage, null, { cell, count: rest.length, round: 2 });
  const now = new Date().toISOString();
  const picks = new Map(res.data.picks.filter((p) => rest.some((f) => f.id === p.id)).map((p) => [p.id, p.why]));
  for (const [id, why] of picks) {
    await db.from("place_candidates").update({ status: "shortlisted", reason: `2. Runde: ${why}`, updated_at: now }).eq("id", id);
  }
  const others = rest.filter((f) => !picks.has(f.id)).map((f) => f.id);
  if (others.length) {
    await db.from("place_candidates").update({ reason: "2. Runde: nicht gewählt", updated_at: now }).in("id", others);
  }
  return picks.size;
}

/** Wikipedia-Orte einer Zelle holen und per Triage vorsortieren. */
async function scanCell(db: DB, cell: string) {
  const c = cellCenter(cell);
  const places = await placesAround(c.lat, c.lon, cellSearchRadius(cell));
  const rows = places.map((p) => ({
    source: SOURCE, source_id: String(p.pageid), title: p.title, description: p.description,
    location: `SRID=4326;POINT(${p.lon} ${p.lat})`, cell: cellOf(p),
  }));
  if (rows.length) {
    const { error } = await db.from("place_candidates").upsert(rows, { onConflict: "source,source_id", ignoreDuplicates: true });
    if (error) throw error;
  }
  // Nur die Kandidaten dieser Zelle, die noch nie beurteilt wurden.
  const { data: fresh, error } = await db.from("place_candidates").select("id, source_id, title, description")
    .eq("cell", cell).eq("status", "new");
  if (error) throw error;
  let shortlisted = 0;
  if (fresh?.length) {
    await guardLlm(db);
    const lengths = new Map(places.map((p) => [String(p.pageid), p.length]));
    const { data: existing } = await db.rpc("pipeline_stories_near", { p_lat: c.lat, p_lon: c.lon, p_radius_m: 10_000 });
    const res = await triage(
      fresh.map((f) => ({ id: f.id, title: f.title, description: f.description ?? "", length: lengths.get(f.source_id) ?? 0 })),
      (existing ?? []).map((s: any) => `${s.title} (${s.place_name})`),
    );
    await logLlm(db, "triage", res.usage, null, { cell, count: fresh.length });
    const picks = new Map(res.data.picks.filter((p) => fresh.some((f) => f.id === p.id)).map((p) => [p.id, p.why]));
    shortlisted = picks.size;
    for (const [id, why] of picks) {
      await db.from("place_candidates").update({ status: "shortlisted", reason: why, updated_at: new Date().toISOString() }).eq("id", id);
    }
    const skipped = fresh.filter((f) => !picks.has(f.id)).map((f) => f.id);
    if (skipped.length) {
      await db.from("place_candidates").update({ status: "skipped", updated_at: new Date().toISOString() }).in("id", skipped);
    }
  }
  const { error: e4 } = await db.from("scan_cells").upsert({ cell, found: places.length, shortlisted, scanned_at: new Date().toISOString() });
  if (e4) throw e4;
}

/** Artikel lesen, urteilen lassen, ggf. schreiben und vertonen. */
async function processCandidate(db: DB, c: any, offPath: number, dryRun: boolean): Promise<Outcome> {
  try {
    await guardLlm(db);
    const art = await articleText(Number(c.source_id));
    const { data: existing } = await db.rpc("pipeline_stories_near", { p_lat: c.lat, p_lon: c.lon, p_radius_m: 8_000 });
    const res = await writeStory({
      title: c.title, description: c.description ?? "", article: art.text, url: art.url,
      existingNearby: (existing ?? []).map((s: any) => `${s.title} (${s.place_name})${s.hook ? `: ${s.hook}` : ""}`),
    });
    await logLlm(db, "write", res.usage, c.id, { title: c.title, verdict: res.data.verdict, score: res.data.score });
    const d = res.data;
    if (d.verdict !== "story" || d.score < MIN_SCORE || d.text.trim().length < 200) {
      await setStatus(db, c.id, "rejected", `${d.score}/10: ${d.reason}`, d.score);
      return { candidate: c.id, title: c.title, status: "rejected", score: d.score, reason: d.reason };
    }
    const draft = { ...d, tags: d.tags.filter((t) => (TAGS as readonly string[]).includes(t)), radius_km: d.radius_km };
    const radius = triggerRadius(d.radius_km, offPath, d.significance);
    if (dryRun) {
      await saveStory(db, c.id, c.source_id, draft, radius, art.url, null);
      return { candidate: c.id, title: c.title, status: "drafted", score: d.score, story: draft };
    }
    const voiced = await voice(db, c.id, d.text);
    await saveStory(db, c.id, c.source_id, draft, radius, art.url, voiced);
    return { candidate: c.id, title: c.title, status: voiced ? "done" : "drafted", score: d.score, story: draft,
      reason: voiced ? undefined : "Tageslimit für Vertonung erreicht, als Entwurf gespeichert" };
  } catch (e) {
    await setStatus(db, c.id, "failed", String((e as Error).message ?? e).slice(0, 500));
    return { candidate: c.id, title: c.title, status: "failed", reason: String((e as Error).message ?? e) };
  }
}

/** Gespeicherten Entwurf vertonen und veröffentlichen. */
async function voiceCandidate(db: DB, candidateId: string): Promise<Outcome> {
  const { data: c, error } = await db.from("place_candidates")
    .select("id, title, source_id, story_id, stories(id, slug, title, body, tags, tone, hook, quality_score, radius_m, source_url, places(name))")
    .eq("id", candidateId).single();
  if (error || !c) return { candidate: candidateId, title: "?", status: "failed", reason: String(error?.message) };
  const s: any = (c as any).stories;
  if (!s) {
    await setStatus(db, candidateId, "shortlisted", "Entwurf fehlte");
    return { candidate: candidateId, title: c.title, status: "failed", reason: "kein Entwurf" };
  }
  try {
    const voiced = await voice(db, candidateId, s.body);
    if (!voiced) {
      await setStatus(db, candidateId, "drafted", "Tageslimit für Vertonung erreicht");
      return { candidate: candidateId, title: s.title, status: "drafted", reason: "Tageslimit erreicht" };
    }
    const draft: StoryDraft = {
      verdict: "story", reason: "", score: s.quality_score ?? 0, hook: s.hook ?? "", title: s.title,
      place_name: s.places?.name ?? c.title, text: s.body, tags: s.tags, tone: s.tone ?? "", radius_km: (s.radius_m ?? 2500) / 1000,
    };
    await saveStory(db, candidateId, c.source_id, draft, s.radius_m ?? 2500, s.source_url, voiced);
    return { candidate: candidateId, title: s.title, status: "done", score: draft.score };
  } catch (e) {
    await setStatus(db, candidateId, "drafted", `Vertonung fehlgeschlagen: ${String((e as Error).message ?? e).slice(0, 300)}`);
    return { candidate: candidateId, title: s.title, status: "failed", reason: String((e as Error).message ?? e) };
  }
}

interface Voiced { hash: string; path: string; durationS: number; bytes: number }

/** Vertonen mit Cache (gleicher Hash = vorhandene Datei) und Tageslimit. null = Limit erreicht. */
async function voice(db: DB, candidateId: string, text: string): Promise<Voiced | null> {
  const hash = await audioHash(text);
  const path = `${hash}.mp3`;
  const { data: existing } = await db.from("audio_assets").select("hash, duration_s, bytes").eq("hash", hash).maybeSingle();
  if (existing) return { hash, path, durationS: Number(existing.duration_s ?? 0), bytes: existing.bytes ?? 0 };

  const since = new Date(Date.now() - 24 * 3600_000).toISOString();
  const { data: used } = await db.from("generation_log").select("chars").eq("kind", "tts").gte("created_at", since);
  const usedChars = (used ?? []).reduce((s, r) => s + (r.chars ?? 0), 0);
  if (usedChars + text.length > TTS_CHARS_PER_DAY) return null;

  const { mp3, durationS, ms } = await synthesize(text);
  await log(db, "tts", { candidate: candidateId, chars: text.length, ms, detail: { model: TTS_MODEL, voice: TTS_VOICE } });
  const { error } = await db.storage.from("audio").upload(path, mp3, { contentType: "audio/mpeg", upsert: true });
  if (error) throw new Error(`Upload: ${error.message}`);
  return { hash, path, durationS, bytes: mp3.byteLength };
}

async function saveStory(db: DB, candidateId: string, sourceId: string, d: StoryDraft, radiusM: number,
  sourceUrl: string | null, v: Voiced | null) {
  const { error } = await db.rpc("pipeline_save_story", {
    p_candidate: candidateId, p_slug: `wp-${sourceId}`, p_title: d.title, p_body: d.text, p_tags: d.tags,
    p_tone: d.tone, p_hook: d.hook, p_score: d.score, p_radius_m: Math.round(radiusM), p_source_url: sourceUrl,
    p_model: LLM_MODEL, p_place_name: d.place_name, p_status: v ? "published" : "draft",
    p_audio_hash: v?.hash ?? null, p_audio_model: v ? TTS_MODEL : null, p_voice_id: v ? TTS_VOICE : null,
    p_storage_path: v?.path ?? null, p_duration_s: v?.durationS ?? null, p_bytes: v?.bytes ?? null,
  });
  if (error) throw new Error(`Speichern: ${error.message}`);
  if (d.significance) {
    const { error: e2 } = await db.from("stories").update({ significance: d.significance }).eq("slug", `wp-${sourceId}`);
    if (e2) throw new Error(`Bedeutungsstufe: ${e2.message}`);
  }
}

// ---------------------------------------------------------------------------------------------
// Import: Texte, die anderswo geschrieben wurden (z. B. übergangsweise in einer Claude-Sitzung).

interface ImportStory {
  pageid?: number; slug?: string; title: string; place_name: string; lat: number; lon: number;
  text: string; tags: string[]; tone: string; hook: string; score?: number; radius_km: number; source_url?: string;
  significance?: "ort" | "region" | "wahrzeichen";
}

async function runImport(db: DB, body: any) {
  const items: ImportStory[] = Array.isArray(body.stories) ? body.stories : [];
  if (!items.length) throw new Error("stories fehlt");
  const out: Outcome[] = [];
  for (const s of items) {
    const source = s.pageid ? SOURCE : "manual";
    const sourceId = s.pageid ? String(s.pageid) : String(s.slug ?? "");
    if (!sourceId || !s.text || !Number.isFinite(s.lat) || !Number.isFinite(s.lon)) {
      out.push({ candidate: "", title: s.title, status: "failed", reason: "pageid/slug, text, lat, lon nötig" });
      continue;
    }
    const { data: cand, error } = await db.from("place_candidates").upsert({
      source, source_id: sourceId, title: s.place_name, location: `SRID=4326;POINT(${s.lon} ${s.lat})`,
      cell: cellOf(s), status: "shortlisted", reason: "importiert", updated_at: new Date().toISOString(),
    }, { onConflict: "source,source_id" }).select("id").single();
    if (error || !cand) { out.push({ candidate: "", title: s.title, status: "failed", reason: error?.message }); continue; }
    const draft: StoryDraft = {
      verdict: "story", reason: "", score: s.score ?? 8, hook: s.hook, title: s.title, place_name: s.place_name,
      text: s.text.trim(), tags: s.tags.filter((t) => (TAGS as readonly string[]).includes(t)), tone: s.tone,
      radius_km: s.radius_km, significance: s.significance,
    };
    const radius = triggerRadius(s.radius_km, 0, s.significance);
    try {
      const v = body.voice ? await voice(db, cand.id, draft.text) : null;
      await saveStory(db, cand.id, sourceId, draft, radius, s.source_url ?? null, v);
      out.push({ candidate: cand.id, title: s.title, status: v ? "done" : "drafted",
        reason: body.voice && !v ? "Tageslimit erreicht" : undefined });
    } catch (e) {
      out.push({ candidate: cand.id, title: s.title, status: "failed", reason: String((e as Error).message ?? e) });
    }
  }
  return { outcomes: out, new_stories: out.filter((o) => o.status === "done").length };
}

async function runVoice(db: DB, body: any) {
  const ids: string[] = Array.isArray(body.candidate_ids) ? body.candidate_ids : [];
  const { data: claimed, error } = await db.rpc("pipeline_claim", { p_ids: ids, p_statuses: ["drafted"] });
  if (error) throw error;
  const out: Outcome[] = [];
  for (const c of claimed ?? []) out.push(await voiceCandidate(db, c.id));
  return { outcomes: out, new_stories: out.filter((o) => o.status === "done").length };
}

// ---------------------------------------------------------------------------------------------

async function guardLlm(db: DB) {
  // Gemeinsamer Deckel mit „ask“: Aufrufe/Tag, Dollar/Tag, Dollar/Monat (siehe _shared/budget.ts).
  await guardLlmBudget(db);
}

async function logLlm(db: DB, step: string, u: Usage, candidate: string | null, detail: Record<string, unknown>) {
  await log(db, "llm", { candidate, input_tokens: u.input_tokens, output_tokens: u.output_tokens, ms: u.ms,
    detail: { step, model: LLM_MODEL, ...detail } });
}

async function log(db: DB, kind: string, row: Record<string, unknown>) {
  const { error } = await db.from("generation_log").insert({ kind, ...row });
  if (error) console.error("log", error.message);
}

async function setStatus(db: DB, id: string, status: string, reason?: string, score?: number) {
  await db.from("place_candidates").update({ status, reason, score, updated_at: new Date().toISOString() }).eq("id", id);
}

function num(v: unknown): number | undefined {
  const n = Number(v);
  return v === null || v === undefined || !Number.isFinite(n) ? undefined : n;
}

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json; charset=utf-8" } });
}
