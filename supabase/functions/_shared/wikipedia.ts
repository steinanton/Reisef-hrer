// Orte und Artikeltexte aus der deutschen Wikipedia (Quelle für die Story-Suche).

const API = "https://de.wikipedia.org/w/api.php";
const UA = "ReisefuehrerPrototyp/0.1 (private Testinstallation; Geschichten zu Orten an der Strecke)";

export interface WikiPlace {
  pageid: number;
  title: string;
  description: string;
  lat: number;
  lon: number;
  length: number; // Artikellänge in Bytes, grober Hinweis auf Stoffmenge
  wikidata?: string;
}

async function call(params: Record<string, string>): Promise<any> {
  const url = new URL(API);
  for (const [k, v] of Object.entries({ format: "json", formatversion: "2", ...params })) url.searchParams.set(k, v);
  for (let attempt = 0; ; attempt++) {
    const res = await fetch(url, { headers: { "User-Agent": UA, "Api-User-Agent": UA } });
    if (res.ok) return await res.json();
    if (attempt >= 2 || (res.status < 500 && res.status !== 429)) {
      throw new Error(`Wikipedia ${res.status}: ${(await res.text()).slice(0, 200)}`);
    }
    await new Promise((r) => setTimeout(r, 1000 * (attempt + 1)));
  }
}

/** Alle Artikel mit Koordinate im Umkreis (max. 10 km, max. 100 Treffer). */
export async function placesAround(lat: number, lon: number, radiusM: number): Promise<WikiPlace[]> {
  const data = await call({
    action: "query",
    generator: "geosearch",
    ggscoord: `${lat}|${lon}`,
    ggsradius: String(Math.min(10_000, Math.round(radiusM))),
    ggslimit: "100",
    ggsnamespace: "0",
    prop: "coordinates|description|info|pageprops",
    ppprop: "wikibase_item|disambiguation",
    colimit: "max",
  });
  const pages: any[] = data?.query?.pages ?? [];
  return pages
    .filter((p) => p.coordinates?.length && !p.pageprops?.disambiguation)
    .map((p) => ({
      pageid: p.pageid,
      title: p.title,
      description: p.description ?? "",
      lat: p.coordinates[0].lat,
      lon: p.coordinates[0].lon,
      length: p.length ?? 0,
      wikidata: p.pageprops?.wikibase_item,
    }));
}

/** Kompletter Artikeltext als Klartext. Sehr lange Artikel werden nach `maxChars` gekürzt (gekennzeichnet). */
export async function articleText(pageid: number, maxChars = 24_000): Promise<{ title: string; text: string; url: string }> {
  const data = await call({
    action: "query",
    pageids: String(pageid),
    prop: "extracts|info",
    explaintext: "1",
    exsectionformat: "plain",
    inprop: "url",
  });
  const p = data?.query?.pages?.[0];
  if (!p || p.missing) throw new Error(`Artikel ${pageid} nicht gefunden`);
  let text: string = p.extract ?? "";
  // Literatur, Weblinks usw. am Ende tragen nichts zur Geschichte bei.
  const cut = text.search(/\n(Literatur|Weblinks|Einzelnachweise|Anmerkungen|Quellen)\n/);
  if (cut > 0) text = text.slice(0, cut);
  if (text.length > maxChars) text = text.slice(0, maxChars) + "\n[… Artikel hier gekürzt]";
  return { title: p.title, text, url: p.fullurl ?? `https://de.wikipedia.org/?curid=${pageid}` };
}
