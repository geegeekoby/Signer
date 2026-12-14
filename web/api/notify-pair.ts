// Called by the Assign iOS app to exchange a pairing code for a per-device token + ntfy topic.
import { json } from "./_lib/http.js";
import { randomId } from "./_lib/crypto.js";
import { loadCfg, saveCfg, ntfyUrl, ntfyDeepLink } from "./_lib/notify.js";

export async function POST(req: Request) {
  const body = (await req.json().catch(() => ({}))) as { code?: string };
  const c = await loadCfg();
  if (!c.pair || c.pair.exp < Date.now() || !body.code || body.code.toUpperCase() !== c.pair.code) {
    await new Promise(r => setTimeout(r, 800));
    return json({ error: "Invalid or expired pairing code" }, 401);
  }
  const token = randomId(24);
  c.devices[token] = { pairedAt: Date.now() };
  delete c.pair;
  await saveCfg(c);
  // The app stores the token (used by injected apps) and subscribes to the topic.
  return json({ token, ntfyTopic: c.topic, ntfyUrl: ntfyUrl(c.topic), ntfyDeepLink: ntfyDeepLink(c.topic), ingestUrl: new URL("/api/notify-ingest", req.url).toString() });
}
