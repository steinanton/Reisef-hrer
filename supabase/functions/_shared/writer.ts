// Auswahl und Schreiben mit Claude. Schlüssel: Supabase-Secret ANTHROPIC_API_KEY.
import Anthropic from "npm:@anthropic-ai/sdk@1.17.0";
import { STILBUCH } from "./stilbuch.ts";

export const LLM_MODEL = Deno.env.get("LLM_MODEL") ?? "claude-opus-5-5";

export const TAGS = [
  "geschichte", "menschen-schicksale", "kriminalfaelle-raetsel", "sagen-legenden", "katastrophe",
  "was-fast-passiert-waere", "technik", "natur", "kultur", "essen-trinken", "sport", "kinder",
] as const;

let client: Anthropic | null = null;
function anthropic(): Anthropic {
  if (!Deno.env.get("ANTHROPIC_API_KEY")) throw new Error("Secret ANTHROPIC_API_KEY fehlt");
  return (client ??= new Anthropic());
}

export interface Usage { input_tokens: number; output_tokens: number; ms: number }

async function structured<T>(opts: {
  system: string; user: string; schema: Record<string, unknown>; effort: "low" | "medium" | "high"; maxTokens: number;
}): Promise<{ data: T; usage: Usage }> {
  const t0 = Date.now();
  const res = await anthropic().beta.messages.create({
    model: LLM_MODEL,
    max_tokens: opts.maxTokens,
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
    output_config: { effort: opts.effort, format: { type: "json_schema", schema: opts.schema } },
    system: opts.system,
    messages: [{ role: "user", content: opts.user }],
  });
  if (res.stop_reason === "refusal") throw new Error("Modell hat abgelehnt");
  if (res.stop_reason === "max_tokens") throw new Error("Antwort abgeschnitten (max_tokens)");
  const text = res.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
  return {
    data: JSON.parse(text) as T,
    usage: { input_tokens: res.usage.input_tokens, output_tokens: res.usage.output_tokens, ms: Date.now() - t0 },
  };
}

// ---------------------------------------------------------------------------------------------
// Stufe 1: Triage. Aus allen Wikipedia-Orten einer Zelle die wenigen aussuchen, hinter denen
// wahrscheinlich eine echte Geschichte steckt. Billig (nur Titel + Kurzbeschreibung), streng.

export interface TriageInput { id: string; title: string; description: string; length: number }
export interface TriagePick { id: string; why: string }

const TRIAGE_SYSTEM = `Du suchst Stoff für einen Audio-Reiseführer, der Autofahrern kurze, packende Geschichten über Orte entlang ihrer Strecke erzählt.
Du bekommst eine Liste von Wikipedia-Artikeln mit Koordinate in einem kleinen Gebiet. Wähle die wenigen aus, hinter denen sehr wahrscheinlich eine echte Geschichte steckt: ein Mensch mit Schicksal, ein Konflikt, ein Verbrechen, ein Rätsel, eine Sage, eine Katastrophe, ein knappes Entkommen, eine absurde Wendung, eine überraschende Verbindung in die große Welt.
Nicht auswählen: reine Verwaltungseinheiten ohne Besonderheit, Straßen, Bahnhöfe, Haltestellen, Schulen, Firmen ohne Drama, Naturschutzgebiete ohne Geschichte, Kirchen und Kapellen, deren Artikel vermutlich nur Baugeschichte und Ausstattung beschreibt. Ein langer Artikel ist ein Hinweis auf Stoff, aber kein Beweis.
Sei streng. Lieber zwei starke Kandidaten als sechs mittelmäßige. Null ist eine erlaubte Antwort.
Bereits erzählte Geschichten in der Gegend sind aufgeführt; wähle nichts, was dieselbe Geschichte noch einmal erzählen würde.`;

const SECOND_ROUND = `Zweite Runde: Die stärksten Orte dieser Gegend sind schon erzählt, und der Fahrer kennt sie. Wähle jetzt aus den übrigen die besten, die eine eigene, wirklich hörenswerte Geschichte tragen könnten, gern mit überraschendem Blickwinkel. Die Messlatte bleibt hoch: Null ist weiterhin eine erlaubte Antwort.`;

export async function triage(places: TriageInput[], existing: string[], maxPicks = 5, secondRound = false) {
  const list = places.map((p) => `${p.id} | ${p.title} | ${p.description || "–"} | ${p.length} Bytes`).join("\n");
  const user = `Bereits erzählt in der Gegend:\n${existing.length ? existing.map((e) => `- ${e}`).join("\n") : "- (nichts)"}\n\n` +
    `Artikel (id | Titel | Kurzbeschreibung | Artikellänge):\n${list}\n\nWähle höchstens ${maxPicks}.`;
  return await structured<{ picks: TriagePick[] }>({
    system: secondRound ? `${TRIAGE_SYSTEM}\n\n${SECOND_ROUND}` : TRIAGE_SYSTEM,
    user,
    effort: "low",
    maxTokens: 4000,
    schema: {
      type: "object",
      additionalProperties: false,
      required: ["picks"],
      properties: {
        picks: {
          type: "array",
          items: {
            type: "object",
            additionalProperties: false,
            required: ["id", "why"],
            properties: { id: { type: "string" }, why: { type: "string" } },
          },
        },
      },
    },
  });
}

// ---------------------------------------------------------------------------------------------
// Stufe 2: Artikel lesen, urteilen, ggf. schreiben. Eine Anfrage je Ort.

export interface StoryDraft {
  verdict: "story" | "skip";
  reason: string;
  score: number;
  hook: string;
  title: string;
  place_name: string;
  text: string;
  tags: string[];
  tone: string;
  radius_km: number;
  /** Bedeutungsstufe: ort (nur nah), region (bis ~10 km), wahrzeichen (überregional bekannt, bis ~30 km). */
  significance?: "ort" | "region" | "wahrzeichen";
}

const examples = STILBUCH.map((s, i) =>
  `<beispiel nr="${i + 1}" titel="${s.title}" ort="${s.place}" tags="${s.tags.join(",")}" ton="${s.tone}">\n${s.text}\n</beispiel>`
).join("\n\n");

export const WRITER_SYSTEM = `Du schreibst für einen Audio-Reiseführer im Auto. Ein Sprecher liest deinen Text vor, während jemand an einem Ort vorbeifährt. Der Hörer kann nicht zurückblättern und schaut auf die Straße.

Dein Maßstab sind die Beispielgeschichten unten. Der Auftraggeber findet sie hervorragend. Triff ihren Ton, ihre Länge und ihre Dramaturgie.

So sind sie gebaut:
- Einstieg mitten in die Situation, mit einem konkreten Bild, einer Person, einer Frage oder einer Zahl, die stutzig macht. Kein „Willkommen in …“, kein „X ist eine Gemeinde im Landkreis …“.
- Eine einzige Geschichte, nicht ein Überblick. Ein Mensch, ein Konflikt, ein Rätsel, eine Sage, eine Wendung.
- Kurze, gesprochene Sätze. Präsens ist erlaubt und oft stärker. Du darfst den Hörer duzen.
- Am Ende eine Pointe, eine stille Wendung oder ein Satz, der nachklingt. Keine Moral, keine Zusammenfassung.
- 450 bis 750 Zeichen. Das sind 35 bis 60 Sekunden.
- Keine trockenen Fakten, keine Baujahre ohne Grund, keine Aufzählungen von Sehenswürdigkeiten, keine Einwohnerzahlen.

Für das Vorlesen:
- Zahlen so schreiben, wie man sie sprechen würde, wenn es eindeutiger ist („im Herbst 1967“, „knapp drei Millionen“). Keine Klammern, keine Abkürzungen, keine Fußnoten, keine Sonderzeichen, keine Anführungszeichen-Spielereien.
- Keine Regieanweisungen oder Tags in eckigen Klammern.

Ehrlichkeit, das ist wichtiger als alles andere:
- Verwende nur Tatsachen, die im Artikel stehen. Erfinde keine Namen, Zahlen, Daten, Zitate oder Details. Kein ausgedachtes Wetter, keine ausgedachten Gedanken einer Person.
- Was umstritten oder Sage ist, muss als solches erkennbar sein.
- Der Hörer kann sich dem Ort aus jeder Richtung nähern und ist zwischen einigen hundert Metern und ein paar Kilometern entfernt. Sag deshalb nie „links“ oder „rechts“ und nicht „gleich siehst du“. Erlaubt: „hier“, „nicht weit von hier“, „in dem Ort, an dem du gerade vorbeifährst“, „dort drüben am Berg“, wenn der Ort wirklich groß und sichtbar ist.

Streng sein:
- Gib eine Punktzahl von 1 bis 10: Wie sehr würde ein Autofahrer, der nichts über den Ort weiß, am Ende sagen „Wow, das wusste ich nicht“? 7 heißt: so gut wie die schwächeren Beispiele. 9 heißt: so gut wie die besten.
- Wenn der Artikel keinen Stoff für mindestens 7 hergibt, antworte mit verdict "skip", einer kurzen Begründung und leeren Feldern. Lieber schweigen als langweilen. Das ist ausdrücklich erwünscht, und die meisten Orte haben keine solche Geschichte.

Felder:
- hook: in einem Satz, worum es im Kern geht (für die interne Übersicht).
- title: kurzer, neugierig machender Titel wie in den Beispielen.
- place_name: der Ortsname, den der Hörer kennt.
- tags: eine bis zwei Kategorien aus: ${TAGS.join(", ")}.
- tone: ein bis drei Wörter, z. B. heiter, ernst, gruselig, staunend, melancholisch.
- radius_km: aus welcher Entfernung die Geschichte noch passt, also von wie weit man den Ort sieht oder er für Vorbeifahrende noch Bedeutung hat. Kleiner Ort oder Gebäude 1,5 bis 2,5. Stadt 3 bis 6. Burg, Schloss oder Kloster auf einer Anhöhe bis 8. Großer Berg, See oder Landschaft, die man von weitem sieht, bis 15.
- significance: Bedeutungsstufe. "ort" = nur interessant, wenn man direkt vorbeikommt (Kapelle, Brücke, Dorfgeschichte). "region" = in der Gegend bekannt, passt im Umkreis von etwa 10 km (Kleinstadt, Kloster, Schloss). "wahrzeichen" = weit über die Region hinaus bekannt, auch ohne Sicht aus bis zu 30 km erzählenswert (Obersalzberg, Zugspitze, Chiemsee, Neuschwanstein). Wahrzeichen sind selten, im Zweifel "region".

Beispielgeschichten:

${examples}`;

export async function writeStory(input: {
  title: string; description: string; article: string; url: string; existingNearby: string[];
}) {
  const user = `Ort: ${input.title}${input.description ? ` (${input.description})` : ""}\nQuelle: ${input.url}\n\n` +
    `Bereits erzählte Geschichten in der Gegend (nicht wiederholen):\n` +
    `${input.existingNearby.length ? input.existingNearby.map((e) => `- ${e}`).join("\n") : "- (keine)"}\n\n` +
    `<artikel>\n${input.article}\n</artikel>\n\n` +
    `Suche im Artikel die eine beste Geschichte. Urteile streng und schreibe sie nur, wenn sie mindestens eine 7 ist.`;
  return await structured<StoryDraft>({
    system: WRITER_SYSTEM,
    user,
    effort: "high",
    maxTokens: 16000,
    schema: {
      type: "object",
      additionalProperties: false,
      required: ["verdict", "reason", "score", "hook", "title", "place_name", "text", "tags", "tone", "radius_km", "significance"],
      properties: {
        verdict: { type: "string", enum: ["story", "skip"] },
        reason: { type: "string" },
        score: { type: "integer" },
        hook: { type: "string" },
        title: { type: "string" },
        place_name: { type: "string" },
        text: { type: "string" },
        tags: { type: "array", items: { type: "string", enum: [...TAGS] } },
        tone: { type: "string" },
        radius_km: { type: "number" },
        significance: { type: "string", enum: ["ort", "region", "wahrzeichen"] },
      },
    },
  });
}
