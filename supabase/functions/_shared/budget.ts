// Gemeinsamer Kostendeckel für alle Claude-Aufrufe (Pipeline, Rückfragen, „Erzähl mir mehr“).
// Gezählt wird aus generation_log (kind = 'llm', mit Token-Zahlen). Vor jedem Aufruf prüfen;
// ist ein Deckel erreicht, wird nicht mehr aufgerufen, bis genug Zeit vergangen ist.
//
// Secrets (alle optional):
//   LLM_CALLS_PER_DAY    Aufrufe in 24 h               (Standard 200)
//   LLM_USD_PER_DAY      Dollar in 24 h                (Standard 3)
//   LLM_USD_PER_MONTH    Dollar in 30 Tagen            (Standard 30)
//   LLM_PRICE_IN/OUT     Dollar je 1 Mio. Tokens       (Standard 4 / 20, Claude Opus 5.5)

// deno-lint-ignore no-explicit-any
type DB = any;

const CALLS_PER_DAY = Number(Deno.env.get("LLM_CALLS_PER_DAY") ?? 200);
const USD_PER_DAY = Number(Deno.env.get("LLM_USD_PER_DAY") ?? 3);
const USD_PER_MONTH = Number(Deno.env.get("LLM_USD_PER_MONTH") ?? 30);
const PRICE_IN = Number(Deno.env.get("LLM_PRICE_IN") ?? 4);
const PRICE_OUT = Number(Deno.env.get("LLM_PRICE_OUT") ?? 20);

export interface Spend { calls24h: number; usd24h: number; usd30d: number }

export async function llmSpend(db: DB): Promise<Spend> {
  const since30 = new Date(Date.now() - 30 * 24 * 3600_000).toISOString();
  const since24 = Date.now() - 24 * 3600_000;
  const { data, error } = await db.from("generation_log")
    .select("created_at, input_tokens, output_tokens").eq("kind", "llm").gte("created_at", since30).limit(20000);
  if (error) throw new Error(`Kostenprüfung fehlgeschlagen: ${error.message}`);
  let calls24h = 0, usd24h = 0, usd30d = 0;
  for (const r of data ?? []) {
    const usd = ((r.input_tokens ?? 0) * PRICE_IN + (r.output_tokens ?? 0) * PRICE_OUT) / 1e6;
    usd30d += usd;
    if (new Date(r.created_at).getTime() >= since24) { calls24h++; usd24h += usd; }
  }
  return { calls24h, usd24h, usd30d };
}

/** Wirft einen Fehler mit verständlicher Meldung, wenn ein Deckel erreicht ist. */
export async function guardLlmBudget(db: DB): Promise<Spend> {
  const s = await llmSpend(db);
  if (s.calls24h >= CALLS_PER_DAY) throw new BudgetError(`Tageslimit erreicht (${CALLS_PER_DAY} Claude-Aufrufe in 24 Stunden)`);
  if (s.usd24h >= USD_PER_DAY) throw new BudgetError(`Tagesbudget erreicht (${USD_PER_DAY} Dollar in 24 Stunden)`);
  if (s.usd30d >= USD_PER_MONTH) throw new BudgetError(`Monatsbudget erreicht (${USD_PER_MONTH} Dollar in 30 Tagen)`);
  return s;
}

export class BudgetError extends Error {}
