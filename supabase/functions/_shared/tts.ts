// Vertonung mit ElevenLabs. Schlüssel kommt aus dem Supabase-Secret ELEVENLABS_API_KEY.

export const TTS_MODEL = Deno.env.get("TTS_MODEL") ?? "eleven_v4";
export const TTS_VOICE = Deno.env.get("TTS_VOICE_ID") ?? "re2r5d74PqDzicySNW0I"; // Leon Stern
const BITRATE = 128_000;

/** Inhalts-Hash wie im Schema: sha256(model|voice_id|text), hex. */
export async function audioHash(text: string, model = TTS_MODEL, voice = TTS_VOICE): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${model}|${voice}|${text}`));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function synthesize(text: string): Promise<{ mp3: Uint8Array; durationS: number; ms: number }> {
  const key = Deno.env.get("ELEVENLABS_API_KEY");
  if (!key) throw new Error("Secret ELEVENLABS_API_KEY fehlt");
  const t0 = Date.now();
  const url = `https://api.elevenlabs.io/v1/text-to-speech/${TTS_VOICE}?output_format=mp3_44100_128`;
  for (let attempt = 0; ; attempt++) {
    const res = await fetch(url, {
      method: "POST",
      headers: { "xi-api-key": key, "Content-Type": "application/json", Accept: "audio/mpeg" },
      body: JSON.stringify({ text, model_id: TTS_MODEL }),
    });
    if (res.ok) {
      const mp3 = new Uint8Array(await res.arrayBuffer());
      return { mp3, durationS: Math.round((mp3.byteLength * 8 / BITRATE) * 10) / 10, ms: Date.now() - t0 };
    }
    const body = (await res.text()).slice(0, 300);
    if (attempt >= 1 || (res.status !== 429 && res.status < 500)) throw new Error(`ElevenLabs ${res.status}: ${body}`);
    await new Promise((r) => setTimeout(r, 2000));
  }
}
