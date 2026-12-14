// Part of Assign (GPL-3.0-or-later). Cloud notifier: apps registered from Assign installs, pushed via ntfy.
// All state is a single AES-256-GCM sealed Blob (SIGNER_SECRET). Nothing secret is ever logged or returned.
import { seal, open, randomId } from "./crypto.js";
import { put, head, del } from "@vercel/blob";

const KEY = "state/notify.bin";

export type NotifyMethod = "off" | "local" | "cloud";

export type AppRecord = {
  bundleId: string;
  name?: string;
  method: NotifyMethod;
  // Cloud only: session captured device-side by the injected Assign dylib (never a manual paste page).
  sessionid?: string;
  dsUserId?: string;
  bearer?: string;
  click?: string;        // deep link for the ntfy Click action (e.g. assign://run?id=...)
  sessionAt?: number;      // when the session was last captured
  updatedAt: number;
  expired?: boolean;
  expiredNotified?: boolean;
  backoffUntil?: number;   // throttle/challenge: skip until this time
  backoffNotified?: boolean;
};

export type NotifyConfig = {
  topic: string;                                   // random ntfy topic (Cloud delivery)
  pair?: { code: string; exp: number };            // pending pairing code for the Assign app
  devices: Record<string, { pairedAt: number }>;   // deviceToken -> info
  apps: Record<string, AppRecord>;                 // bundleId -> record
  seen: Record<string, number>;                    // bundleId -> last notified item ts (microseconds)
};

function freshTopic(): string { return "assign-" + randomId(16); }

export async function loadCfg(): Promise<NotifyConfig> {
  try {
    const h = await head(KEY);
    const r = await fetch(h.url + "?v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(10000) });
    if (r.ok) {
      const c = open<NotifyConfig>(Buffer.from(await r.arrayBuffer()));
      if (!c.topic) c.topic = freshTopic();
      c.devices ||= {}; c.apps ||= {}; c.seen ||= {};
      return c;
    }
  } catch { /* fall through to a fresh config */ }
  return { topic: freshTopic(), devices: {}, apps: {}, seen: {} };
}

export async function saveCfg(c: NotifyConfig): Promise<void> {
  await put(KEY, seal(c), {
    access: "public", addRandomSuffix: false, allowOverwrite: true,
    cacheControlMaxAge: 0, contentType: "application/octet-stream",
  });
}

export async function deleteCfg(): Promise<void> { try { await del(KEY); } catch {} }

export const ntfyUrl = (topic: string) => "https://ntfy.sh/" + topic;
export const ntfyDeepLink = (topic: string) => "ntfy://ntfy.sh/" + topic;

// Header values must be latin1-safe; Instagram names can be unicode, so keep the title ASCII and put the rest in the body.
function asciiHeader(s: string): string { return s.replace(/[^\x20-\x7E]/g, "").slice(0, 120) || "Assign"; }

export async function pushNtfy(topic: string, opts: { title: string; body: string; click?: string; tags?: string; priority?: string; icon?: string }): Promise<boolean> {
  try {
    const headers: Record<string, string> = { Title: asciiHeader(opts.title) };
    if (opts.click) headers["Click"] = opts.click;
    if (opts.tags) headers["Tags"] = opts.tags;
    if (opts.priority) headers["Priority"] = opts.priority;
    if (opts.icon && /^https:\/\//.test(opts.icon)) {
      headers["Attach"] = opts.icon; // iOS ntfy shows an attached image as the notification thumbnail
      headers["Filename"] = "icon." + (/\.jpe?g($|\?)/i.test(opts.icon) ? "jpg" : "png");
      headers["Icon"] = opts.icon; // Android only; harmless on iOS
    }
    const r = await fetch(ntfyUrl(topic), { method: "POST", headers, body: opts.body, signal: AbortSignal.timeout(10000) });
    return r.ok;
  } catch { return false; }
}

// Apps whose account the Cloud poller knows how to watch. Local works for any app (on-device).
export const CLOUD_SUPPORTED = new Set(["com.burbn.instagram"]);

// --- Instagram direct inbox via the web private API (sessionid cookie). ---
type IGItem = { timestamp?: string | number; item_type?: string; text?: string; user_id?: string | number };
type IGThread = { thread_id?: string; thread_title?: string; users?: { username?: string; full_name?: string }[]; last_permanent_item?: IGItem };
type IGInbox = { status?: string; viewer?: { pk?: string | number }; inbox?: { threads?: IGThread[] } };

export type IGResult =
  | { ok: true; events: { sender: string; preview: string; ts: number }[]; maxTs: number }
  | { ok: false; reason: "expired" | "throttled" };

export async function pollInstagram(auth: AppRecord, lastTs: number): Promise<IGResult> {
  const cookie = "sessionid=" + (auth.sessionid || "") + (auth.dsUserId ? "; ds_user_id=" + auth.dsUserId : "");
  let r: Response;
  try {
    r = await fetch("https://www.instagram.com/api/v1/direct_v2/inbox/?visual_message_return_type=unseen&thread_message_limit=1&persistentBadging=true&limit=20", {
      headers: {
        "Cookie": cookie,
        "X-IG-App-ID": "936619743392459",
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1",
        "Referer": "https://www.instagram.com/direct/inbox/",
        "Accept": "*/*",
      },
      signal: AbortSignal.timeout(15000),
    });
  } catch { return { ok: true, events: [], maxTs: lastTs }; } // transient network error: skip this round
  if (r.status === 429) return { ok: false, reason: "throttled" };
  const raw = await r.text().catch(() => "");
  if (r.status === 401 || r.status === 403) {
    return { ok: false, reason: /checkpoint|challenge/i.test(raw) ? "throttled" : "expired" };
  }
  let j: IGInbox = {};
  try { j = JSON.parse(raw) as IGInbox; } catch {}
  const msg = ((j as any).message || "").toString().toLowerCase();
  if (/checkpoint|challenge/.test(msg)) return { ok: false, reason: "throttled" };
  if (j.status && j.status !== "ok") return { ok: false, reason: "expired" };
  const viewer = String(j.viewer?.pk ?? "");
  const threads = j.inbox?.threads || [];
  const events: { sender: string; preview: string; ts: number }[] = [];
  let maxTs = lastTs;
  for (const t of threads) {
    const it = t.last_permanent_item;
    if (!it || it.timestamp == null) continue;
    const ts = Number(it.timestamp);
    if (!Number.isFinite(ts)) continue;
    if (ts > maxTs) maxTs = ts;
    if (ts <= lastTs) continue;
    if (String(it.user_id ?? "") === viewer) continue; // skip my own messages
    const u = t.users?.[0];
    const sender = t.thread_title || u?.full_name || u?.username || "Instagram";
    const preview = it.text ? it.text : "[" + (it.item_type || "message") + "]";
    events.push({ sender, preview: preview.slice(0, 160), ts });
  }
  events.sort((a, b) => a.ts - b.ts);
  return { ok: true, events, maxTs };
}
