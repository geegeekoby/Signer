// Part of Assign (GPL-3.0-or-later). Cloud notifier: apps registered from Assign installs, pushed via ntfy.
// All state is a single AES-256-GCM sealed Blob (SIGNER_SECRET). Nothing secret is ever logged or returned.
import { seal, open, randomId, signToken, verifyToken } from "./crypto.js";
import { put, head, del, BlobNotFoundError, BlobPreconditionFailedError } from "@vercel/blob";
import type { CheckRecipe } from "./recipe.js";

const KEY = "state/notify.bin";

// "normal" = no Assign notifications (the app keeps its own extensions). "off" is the old name for it.
export type NotifyMethod = "off" | "normal" | "local" | "cloud";
export const canonMethod = (m: unknown): "normal" | "local" | "cloud" => (m === "local" || m === "cloud" ? m : "normal");

export type AppRecord = {
  bundleId: string;
  name?: string;
  method: NotifyMethod;
  // Cloud only: session captured device-side by the injected Assign dylib (never a manual paste page).
  sessionid?: string;
  dsUserId?: string;
  bearer?: string;
  // Cloud for an app Assign Web can't check itself: ids already pushed, so the same alert isn't sent twice.
  deliveredIds?: string[];
  click?: string;        // deep link for the ntfy Click action (e.g. assign://run?id=...)
  sessionAt?: number;      // when the session was last captured
  updatedAt: number;
  expired?: boolean;
  expiredNotified?: boolean;
  backoffUntil?: number;   // throttle/challenge: skip until this time
  backoffNotified?: boolean;
  // Generic Cloud apps (anything except the Instagram checker): one captured read request.
  recipe?: CheckRecipe;
  recipeKey?: string;
  recipeAt?: number;
  networkStyle?: "http" | "websocket" | "unknown";
  digest?: string;
  unsupportedNotified?: boolean;
};

export type NotifyConfig = {
  topic: string;                                   // random ntfy topic (Cloud delivery)
  pair?: { code: string; exp: number };            // legacy field; new codes are their own blobs
  devices: Record<string, { pairedAt: number }>;   // legacy random deviceToken -> info (new tokens are signed)
  tokensRevokedAt?: number;                        // signed device tokens issued before this are refused
  apps: Record<string, AppRecord>;                 // bundleId -> record
  seen: Record<string, number>;                    // bundleId -> last notified item ts (microseconds)
};

function freshTopic(): string { return "assign-" + randomId(16); }

type ReadCfg = { cfg: NotifyConfig; created: boolean };

function emptyCfg(): NotifyConfig {
  return { topic: freshTopic(), devices: {}, apps: {}, seen: {} };
}

// Only a missing blob means "start fresh". Any other failure throws: saving a fresh config over a
// read error would wipe the topic, paired devices and app list. `created` is an unsaved config.
async function readCfg(): Promise<ReadCfg> {
  let url: string;
  try { url = (await head(KEY)).url; }
  catch (e) {
    if (e instanceof BlobNotFoundError) return { cfg: emptyCfg(), created: true };
    throw e;
  }
  let lastErr: unknown;
  for (let i = 0; i < 3; i++) {
    try {
      const r = await fetch(url + "?v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(10000) });
      if (!r.ok) throw new Error("state read HTTP " + r.status);
      const c = open<NotifyConfig>(Buffer.from(await r.arrayBuffer()));
      if (!c.topic) c.topic = freshTopic();
      c.devices ||= {}; c.apps ||= {}; c.seen ||= {};
      return { cfg: c, created: false };
    } catch (e) { lastErr = e; await new Promise(r => setTimeout(r, 300)); }
  }
  throw lastErr instanceof Error ? lastErr : new Error("Couldn't read notification settings");
}

export async function loadCfg(): Promise<NotifyConfig> {
  return (await readCfg()).cfg;
}

// Persist a missing config without ever overwriting one that already exists. The page and a newly
// paired phone must share one ntfy topic; a read that 404s must not replace a topic that is really there.
export async function loadOrCreateCfg(): Promise<NotifyConfig> {
  const { cfg, created } = await readCfg();
  if (!created) return cfg;
  try {
    await put(KEY, seal(cfg), {
      access: "public", addRandomSuffix: false, allowOverwrite: false,
      cacheControlMaxAge: 0, contentType: "application/octet-stream",
    });
    return cfg;
  } catch (e) {
    if (e instanceof BlobPreconditionFailedError) return loadCfg();
    throw e;
  }
}

// --- Pairing codes: each code is its own blob, so the minute-by-minute poller saving the main
// config can never overwrite a pending code, and a fresh path is never served stale by the CDN.
// No 0/O/1/I/L so a code can't be misread when typed into the app.
const CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
export const normaliseCode = (s: unknown) => String(s || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
export function newPairCode(): string {
  const b = Buffer.from(randomId(8), "hex");
  let out = ""; for (let i = 0; i < 8; i++) out += CODE_ALPHABET[b[i] % CODE_ALPHABET.length];
  return out;
}
const pairKey = (code: string) => "state/notify-pair-" + code + ".bin";
export async function savePairCode(code: string, exp: number): Promise<void> {
  await put(pairKey(code), seal({ code, exp }), { access: "public", addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType: "application/octet-stream" });
}
/** True (and the code is used up) when the code exists and hasn't expired. */
export async function takePairCode(code: string): Promise<boolean> {
  if (!/^[A-Z0-9]{4,16}$/.test(code)) return false;
  let url: string;
  try { url = (await head(pairKey(code))).url; } catch { return false; }
  try {
    const r = await fetch(url + "?v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(10000) });
    if (!r.ok) return false;
    const p = open<{ code: string; exp: number }>(Buffer.from(await r.arrayBuffer()));
    const ok = p.code === code && p.exp > Date.now();
    // Use the pathname. del(url) is the CDN address, and an expired code should not stay redeemable.
    if (ok || p.exp <= Date.now()) { try { await del(pairKey(code)); } catch {} }
    return ok;
  } catch { return false; }
}

// --- Device tokens are signed (HMAC with SIGNER_SECRET), so checking one needs no stored list that a
// concurrent save could drop. Old random tokens in c.devices still work.
export function newDeviceToken(): string { return signToken({ dev: 1, iat: Date.now(), r: randomId(8), exp: Date.now() + 10 * 365 * 86400e3 }); }
export function isDevice(c: NotifyConfig, token: string): boolean {
  if (!token) return false;
  if (c.devices[token]) return true;
  let v: { exp: number; dev?: number; iat?: number } | null = null;
  try { v = verifyToken<{ exp: number; dev?: number; iat?: number }>(token.includes(".") ? token : null); } catch { v = null; }
  return !!v && v.dev === 1 && (!c.tokensRevokedAt || (v.iat ?? 0) > c.tokensRevokedAt);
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

// Apps whose account the Cloud poller knows how to watch while the app is closed.
// Any other app can still use Cloud: the phone forwards notifications the app posts.
// Free Apple IDs sign Instagram as com.burbn.instagram.<TEAMID>, so match the base ID and any suffix.
export const CLOUD_SUPPORTED = new Set(["com.burbn.instagram"]);
export const isCloudSupported = (bundleId: string | undefined | null) =>
  !!bundleId && [...CLOUD_SUPPORTED].some(b => bundleId === b || bundleId.startsWith(b + "."));

export type CloudEvent = { id?: string; title?: string; body?: string };

const eventText = (v: unknown) => String(v ?? "").trim().slice(0, 180);

/** Drops empty and already-delivered alerts. The key is id plus text, so a reused notification id with new text still goes out. */
export function freshCloudEvents(delivered: string[] | undefined, events: CloudEvent[]): { fresh: CloudEvent[]; delivered: string[] } {
  const had = new Set(delivered || []);
  const fresh: CloudEvent[] = [];
  const next = [...(delivered || [])];
  for (const e of events) {
    const title = eventText(e?.title);
    const body = eventText(e?.body);
    if (!title && !body) continue;
    const id = eventText(e?.id).slice(0, 120);
    const key = id + "\n" + title + "\n" + body;
    if (had.has(key)) continue;
    had.add(key);
    next.push(key);
    fresh.push({ id, title, body });
  }
  return { fresh, delivered: next.slice(-200) };
}

/** Session ingest stays Instagram-only. A posted notification is accepted for any bundle ID. */
export function ingestKind(bundleId: string, body: { sessionid?: string; bearer?: string; events?: CloudEvent[] }): "events" | "session" | "reject" {
  if (!bundleId) return "reject";
  if (Array.isArray(body.events) && body.events.length > 0) return "events";
  if ((body.sessionid || body.bearer) && isCloudSupported(bundleId)) return "session";
  return "reject";
}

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
