// Called by the Assign iOS app/installer when it Signs & Installs (or installs) an app.
// Registers the app so it shows up in Assign Web's notification settings. Device-token auth.
import { json } from "./_lib/http.js";
import { loadCfg, saveCfg } from "./_lib/notify.js";
import type { NotifyMethod } from "./_lib/notify.js";

export async function POST(req: Request) {
  const tok = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
  const c = await loadCfg();
  if (!tok || !c.devices[tok]) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { bundleId?: string; name?: string; method?: NotifyMethod };
  if (!body.bundleId) return json({ error: "bundleId required" }, 400);
  const method: NotifyMethod = body.method === "local" || body.method === "cloud" ? body.method : "off";
  const a = c.apps[body.bundleId] || { bundleId: body.bundleId, method, updatedAt: 0 };
  a.name = body.name || a.name;
  // Respect an existing non-off choice unless the app explicitly sends one.
  if (body.method) a.method = method;
  a.updatedAt = Date.now();
  c.apps[body.bundleId] = a;
  await saveCfg(c);
  return json({ ok: true });
}
