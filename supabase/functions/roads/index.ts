// Edge Function „roads“: Straßennetz einer Kachel (0,05° × 0,075°, etwa 5,5 km) aus OpenStreetMap.
// Die App folgt damit der Straße voraus und rechnet an Kreuzungen Wahrscheinlichkeiten (Routenvorschau).
// Einmal von Overpass geholt, dann im öffentlichen Bucket „roads“ gespeichert (roads/v1/<kachel>.json);
// die App liest zuerst dort und ruft diese Funktion nur für noch fehlende Kacheln.
//
// Aufruf: POST {"tile": "955_164"} mit Header x-pipeline-token.  Antwort: die Kachel (JSON).
// Format: { v: 1, tile, n: [[osmNodeId, lat*1e5, lon*1e5], …], w: [[wayId, klasse, oneway, [knotenIndex …], ref?], …] }
//   klasse: 1 motorway, 2 trunk, 3 primary, 4 secondary, 5 tertiary, 6 unclassified; +10 = Auffahrt/Abfahrt (_link)
//   oneway: 1 in Knotenrichtung, -1 entgegen, 0 beide.
// Daten © OpenStreetMap-Mitwirkende, ODbL.

import { createClient } from "npm:@supabase/supabase-js@2.120.0";

const LAT_STEP = 0.05, LON_STEP = 0.075, VERSION = "v1";
const CLASS: Record<string, number> = { motorway: 1, trunk: 2, primary: 3, secondary: 4, tertiary: 5, unclassified: 6 };
const ENDPOINTS = ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"];

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST erwartet" }, 405);
  const token = Deno.env.get("PIPELINE_TOKEN");
  if (!token || req.headers.get("x-pipeline-token") !== token) return json({ error: "nicht berechtigt" }, 401);
  const body = await req.json().catch(() => ({}));
  const m = /^(-?\d{1,5})_(-?\d{1,5})$/.exec(String(body.tile ?? ""));
  if (!m) return json({ error: "tile fehlt (z. B. 955_164)" }, 400);
  const [ty, tx] = [Number(m[1]), Number(m[2])];
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  const path = `${VERSION}/${ty}_${tx}.json`;
  const { data: cached } = await db.storage.from("roads").download(path);
  if (cached && !body.force) return new Response(cached, { headers: { "Content-Type": "application/json" } });

  const s = ty * LAT_STEP, w = tx * LON_STEP, n = s + LAT_STEP, e = w + LON_STEP;
  // Etwas Rand, damit Straßen über die Kachelgrenze verbunden bleiben.
  const pad = 0.003;
  const q = `[out:json][timeout:60];way["highway"~"^(motorway|trunk|primary|secondary|tertiary|unclassified)(_link)?$"]` +
    `(${(s - pad).toFixed(4)},${(w - pad).toFixed(4)},${(n + pad).toFixed(4)},${(e + pad).toFixed(4)});out body;>;out skel qt;`;
  let osm: any = null, lastErr = "";
  for (const url of ENDPOINTS) {
    try {
      const r = await fetch(url, {
        method: "POST", body: "data=" + encodeURIComponent(q),
        headers: { "Content-Type": "application/x-www-form-urlencoded", "User-Agent": "Reisefuehrer-Prototyp/0.1" },
      });
      if (r.ok) { osm = await r.json(); break; }
      lastErr = `${url}: HTTP ${r.status}`;
    } catch (err) { lastErr = `${url}: ${(err as Error).message}`; }
  }
  if (!osm) return json({ error: `Overpass nicht erreichbar (${lastErr})` }, 502);

  const nodes = new Map<number, [number, number]>();
  for (const el of osm.elements ?? []) if (el.type === "node") nodes.set(el.id, [Math.round(el.lat * 1e5), Math.round(el.lon * 1e5)]);
  const index = new Map<number, number>();
  const outNodes: number[][] = [];
  const ways: unknown[] = [];
  for (const el of osm.elements ?? []) {
    if (el.type !== "way") continue;
    const hw: string = el.tags?.highway ?? "";
    const isLink = hw.endsWith("_link");
    const cls = CLASS[hw.replace(/_link$/, "")];
    if (!cls) continue;
    const ow = el.tags?.oneway;
    const implied = hw === "motorway" || hw === "motorway_link" || el.tags?.junction === "roundabout";
    const oneway = ow === "-1" ? -1 : (["yes", "1", "true"].includes(ow) || (implied && ow !== "no")) ? 1 : 0;
    const refs: number[] = [];
    for (const id of el.nodes ?? []) {
      const p = nodes.get(id);
      if (!p) continue;
      let i = index.get(id);
      if (i === undefined) { i = outNodes.length; index.set(id, i); outNodes.push([id, p[0], p[1]]); }
      refs.push(i);
    }
    if (refs.length < 2) continue;
    const ref = el.tags?.ref ? String(el.tags.ref) : undefined;
    ways.push(ref ? [el.id, cls + (isLink ? 10 : 0), oneway, refs, ref] : [el.id, cls + (isLink ? 10 : 0), oneway, refs]);
  }
  const tile = JSON.stringify({ v: 1, tile: `${ty}_${tx}`, n: outNodes, w: ways });
  const { error } = await db.storage.from("roads").upload(path, new Blob([tile], { type: "application/json" }), {
    contentType: "application/json", upsert: true,
  });
  if (error) console.error("Speichern", path, error.message);
  return new Response(tile, { headers: { "Content-Type": "application/json" } });
});

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json; charset=utf-8" } });
}
