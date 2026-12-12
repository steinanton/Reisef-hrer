import { assert, assertEquals } from "jsr:@std/assert@1";
import { destination, distance, relativeToPath } from "./geo.ts";
import { lookaheadMeters, planLookahead, rankCandidates, triggerRadius } from "./plan.ts";

const muc = { lat: 48.1, lon: 11.5 };

Deno.test("Vorlauf wächst mit dem Tempo, 6–20 km", () => {
  assertEquals(lookaheadMeters(30), 6_000);
  assertEquals(lookaheadMeters(130), 20_000);
  assertEquals(lookaheadMeters(200), 20_000);
  assert(lookaheadMeters(90) > 13_000 && lookaheadMeters(90) < 14_000);
});

Deno.test("destination/distance passen zusammen", () => {
  const p = destination(muc, 200, 15_000);
  assert(Math.abs(distance(muc, p) - 15_000) < 1);
});

Deno.test("relativeToPath: vorne, hinten, seitlich", () => {
  const end = destination(muc, 180, 20_000);
  const ahead = destination(destination(muc, 180, 10_000), 90, 2_000);
  const r = relativeToPath(ahead, muc, end);
  assert(Math.abs(r.along - 10_000) < 50, `along ${r.along}`);
  assert(Math.abs(r.off - 2_000) < 50, `off ${r.off}`);
  assert(relativeToPath(destination(muc, 0, 5_000), muc, end).along < 0);
});

Deno.test("planLookahead deckt die Strecke mit Zellen ab", () => {
  const la = planLookahead({ ...muc, course: 180, speed_kmh: 130 });
  assertEquals(la.length, 20_000);
  assert(la.cells.length >= 4 && la.cells.length <= 40, `${la.cells.length} Zellen`);
  const still = planLookahead({ ...muc, speed_kmh: 0 });
  assertEquals(still.length, 0);
  assert(still.cells.length >= 3);
});

Deno.test("rankCandidates: nur voraus und nah an der Strecke, nächste zuerst", () => {
  const la = planLookahead({ ...muc, course: 180, speed_kmh: 130 });
  const at = (d: number, off: number, id: string) => ({ id, status: "shortlisted", ...destination(destination(muc, 180, d), 90, off) });
  const list = [at(12_000, 1_000, "b"), at(5_000, 500, "a"), at(800, 0, "zu-nah"), at(-3_000, 0, "hinten"), at(8_000, 12_000, "abseits")];
  assertEquals(rankCandidates(list, la).map((r) => r.c.id), ["a", "b"]);
  // Autobahn sucht weiter neben der Strecke als die Landstraße.
  const wide = [at(8_000, 7_000, "weit")];
  assertEquals(rankCandidates(wide, la).map((r) => r.c.id), ["weit"]);
  const land = planLookahead({ ...muc, course: 180, speed_kmh: 70 });
  assertEquals(rankCandidates(wide, land).length, 0);
});

Deno.test("triggerRadius: Modellvorschlag, aber Strecke muss den Kreis treffen", () => {
  assertEquals(triggerRadius(2, 0), 2_000);
  assertEquals(triggerRadius(1, 3_000), 4_200);
  assertEquals(triggerRadius(10, 0), 10_000);
  assertEquals(triggerRadius(20, 0), 15_000);
  // Weit neben der Strecke: eigener Radius. Kleiner Ort nur für Nähere, großer See reicht bis zur Strecke.
  assertEquals(triggerRadius(2, 8_000), 2_000);
  assertEquals(triggerRadius(12, 8_000), 12_000);
  assertEquals(triggerRadius(NaN, 0), 2_500);
});
