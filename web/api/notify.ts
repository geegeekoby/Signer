// Owner-only Notifications control (passcode cookie). Never returns device tokens or captured sessions.
import { json, isOwner } from "./_lib/http.js";
import { randomId } from "./_lib/crypto.js";
import { loadCfg, saveCfg, ntfyUrl, ntfyDeepLink, pushNtfy, CLOUD_SUPPORTED } from "./_lib/notify.js";
import type { NotifyMethod } from "./_lib/notify.js";

export async function GET(req: Request) {
  if (!isOwner(req)) return json({ error: "forbidden" }, 403);
  const c = await loadCfg();
  const now = Date.now();
  return json({
    topic: c.topic,
    ntfyUrl: ntfyUrl(c.topic),
    ntfyDeepLink: ntfyDeepLink(c.topic),
    devices: Object.keys(c.devices).length,
    apps: Object.values(c.apps)
      .sort((a, b) => b.updatedAt - a.updatedAt)
      .map(a => ({
        bundleId: a.bundleId,
        name: a.name || a.bundleId,
        method: a.method,
        cloudSupported: CLOUD_SUPPORTED.has(a.bundleId),
        hasSession: !!(a.sessionid || a.bearer),
        expired: !!a.expired,
      })),
    pendingPair: c.pair && c.pair.exp > now ? { code: c.pair.code, expiresInSec: Math.round((c.pair.exp - now) / 1000) } : null,
  });
}

export async function POST(req: Request) {
  if (!isOwner(req)) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { action?: string; bundleId?: string; method?: NotifyMethod; sessionid?: string; dsUserId?: string };
  const c = await loadCfg();
  switch (body.action) {
    case "pair": {
      // Short code the Assign app exchanges for a device token. 10-minute window.
      const code = randomId(4).toUpperCase().slice(0, 8);
      c.pair = { code, exp: Date.now() + 10 * 60 * 1000 };
      await saveCfg(c);
      return json({ code, expiresInSec: 600, ntfyUrl: ntfyUrl(c.topic), ntfyDeepLink: ntfyDeepLink(c.topic) });
    }
    case "setMethod": {
      const a = body.bundleId && c.apps[body.bundleId];
      if (!a) return json({ error: "unknown app" }, 404);
      if (body.method !== "off" && body.method !== "local" && body.method !== "cloud") return json({ error: "bad method" }, 400);
      a.method = body.method; a.updatedAt = Date.now();
      await saveCfg(c);
      return json({ ok: true });
    }
    case "test": {
      const ok = await pushNtfy(c.topic, { title: "Assign", body: "Test notification from Assign. Notifications are working.", tags: "white_check_mark" });
      return json({ ok });
    }
    case "paste": {
      // Hidden testing fallback (no UI, not a page): link a cloud app's session by hand. Instagram by default.
      const bundleId = body.bundleId || "com.burbn.instagram";
      if (!CLOUD_SUPPORTED.has(bundleId)) return json({ error: "unsupported app" }, 400);
      if (!body.sessionid) return json({ error: "sessionid required" }, 400);
      const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
      a.sessionid = body.sessionid; a.dsUserId = body.dsUserId; a.sessionAt = Date.now();
      a.expired = false; a.expiredNotified = false; a.method = "cloud"; a.updatedAt = Date.now();
      c.apps[bundleId] = a; delete c.seen[bundleId];
      await saveCfg(c);
      return json({ ok: true, bundleId });
    }
    case "remove": {
      if (body.bundleId) { delete c.apps[body.bundleId]; delete c.seen[body.bundleId]; await saveCfg(c); }
      return json({ ok: true });
    }
    case "reset": {
      c.apps = {}; c.devices = {}; c.seen = {}; delete c.pair;
      await saveCfg(c);
      return json({ ok: true });
    }
    default:
      return json({ error: "unknown action" }, 400);
  }
}
