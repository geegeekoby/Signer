// Called by the injected Assign dylib inside a signed Cloud app once the user is signed in there.
// Authorised by the per-device token. The posted session is stored encrypted and never logged or returned.
import { json } from "./_lib/http.js";
import { loadCfg, saveCfg, CLOUD_SUPPORTED } from "./_lib/notify.js";
import type { NotifyMethod } from "./_lib/notify.js";

export async function POST(req: Request) {
  const tok = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
  const c = await loadCfg();
  if (!tok || !c.devices[tok]) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { bundleId?: string; sessionid?: string; dsUserId?: string; bearer?: string };
  const bundleId = body.bundleId || "";
  if (!CLOUD_SUPPORTED.has(bundleId)) return json({ error: "unsupported app" }, 400);
  if (!body.sessionid && !body.bearer) return json({ error: "no auth" }, 400);
  const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
  a.sessionid = body.sessionid; a.dsUserId = body.dsUserId; a.bearer = body.bearer; a.sessionAt = Date.now();
  a.expired = false; a.expiredNotified = false;
  if (a.method === "off") a.method = "cloud";
  a.updatedAt = Date.now();
  c.apps[bundleId] = a; delete c.seen[bundleId];
  await saveCfg(c);
  return json({ ok: true });
}
