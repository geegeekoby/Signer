// Generic Cloud check recipes. Instagram keeps its own checker.
// A recipe is the app's own read request (URL, method, headers, body). It is stored only
// inside the sealed notification blob and is never logged or returned to the page.
import { createHash } from "node:crypto";

export type CookiePointer = { name: string; domain: string; path?: string };

export type CheckRecipe = {
  url: string;
  method: string;
  headers: Record<string, string>;
  body?: string;
  cookies?: CookiePointer[];
};

export type SanitizedRecipe = { recipe: CheckRecipe; key: string };

export type CheckState = "off" | "paused" | "resting" | "reopen" | "unsupported" | "waiting" | "active";

export type ReplayDecision =
  | { action: "skip" }
  | { action: "throttle" }
  | { action: "reopen" }
  | { action: "baseline"; digest: string }
  | { action: "same"; digest: string }
  | { action: "notify"; digest: string; preview: string };

export type RecipeApp = {
  method: string;
  name?: string;
  recipe?: CheckRecipe;
  recipeKey?: string;
  recipeAt?: number;
  networkStyle?: "http" | "websocket" | "unknown";
  digest?: string;
  expired?: boolean;
  expiredNotified?: boolean;
  backoffUntil?: number;
  backoffNotified?: boolean;
  sessionAt?: number;
  updatedAt: number;
};

const HEADER_OK = /^(authorization|cookie|accept|accept-language|content-type|user-agent|referer|origin|x-[\w.-]+)$/i;
const SECRET_HEADER = /password|passwd|pwd|secret/i;
const COUNT_KEY = /unread|unseen|badge|notification.?count|pending.?count|message.?count|new.?count/i;
const STRONG_ID = /message_id|msg_id|thread_id|conversation_id|item_id|last_message_id|last_id/i;
const TEXT_KEY = /^(text|body|preview|snippet|message|title|content|caption)$/i;
const VOLATILE = /(^|_)(time|timestamp|nonce|request_id|trace_id|etag|cursor|csrf|updated_at|created_at|server_time|fetched_at|expires_at|latency|duration|uuid|requestid)($|_)|timestamp|serverTime|requestId|csrf/i;

function sha(s: string): string {
  return createHash("sha256").update(s).digest("hex");
}

function ipv4Private(h: string): boolean {
  const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(h);
  if (!m) return false;
  const n = m.slice(1).map(Number);
  if (n.some(x => x > 255)) return true;
  const a = n[0], b = n[1];
  if (a === 0 || a === 10 || a === 127 || a === 255) return true;
  if (a === 169 && b === 254) return true;
  if (a === 172 && b >= 16 && b <= 31) return true;
  if (a === 192 && b === 168) return true;
  if (a === 100 && b >= 64 && b <= 127) return true;
  return false;
}

function ipv6Private(h: string): boolean {
  const x = h.toLowerCase();
  if (x === "::1" || x === "0:0:0:0:0:0:0:1") return true;
  if (x.startsWith("fc") || x.startsWith("fd") || x.startsWith("fe80")) return true;
  if (x.startsWith("::ffff:")) return ipv4Private(x.slice("::ffff:".length));
  return false;
}

/** Public https only. Blocks loopback, link-local, and private addresses so a recipe can't aim at the server itself. */
export function publicHttps(raw: string): boolean {
  let u: URL;
  try { u = new URL(raw); } catch { return false; }
  if (u.protocol !== "https:") return false;
  if (u.username || u.password) return false;
  if (raw.length > 2048) return false;
  const h = u.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (!h || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal") || h === "metadata.google.internal") return false;
  if (h.includes(":")) return !ipv6Private(h);
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(h)) return !ipv4Private(h);
  return true;
}

export function mutatingPath(pathname: string): boolean {
  const parts = pathname.toLowerCase().split("/");
  if (/mark[_-]?(as[_-]?)?(read|seen)/.test(pathname.toLowerCase())) return true;
  return parts.some(seg => /^(send|compose|delete|logout|login|signin|sign-in|upload|typing|receipts?|ack|write|mutate|subscribe)$/.test(seg));
}

function mutatingBody(body: string | undefined): boolean {
  if (!body) return false;
  if (/"password"\s*:|password=|passwd=|\bpwd=/i.test(body)) return true;
  if (/\bmutation\b/i.test(body) && !/\bquery\b/i.test(body)) return true;
  return false;
}

function hasAuth(headers: Record<string, string>): boolean {
  if (headers.Authorization || headers.Cookie) return true;
  return Object.keys(headers).some(k => /^(x-auth|x-access-token|x-session|x-token)/i.test(k) && !!headers[k]);
}

function cleanHeaders(input: unknown): Record<string, string> | null {
  if (!input || typeof input !== "object" || Array.isArray(input)) return {};
  const out: Record<string, string> = {};
  for (const [rawK, rawV] of Object.entries(input as Record<string, unknown>)) {
    if (Object.keys(out).length >= 40) break;
    const k = rawK.trim();
    if (!HEADER_OK.test(k) || SECRET_HEADER.test(k)) continue;
    if (typeof rawV !== "string" || !rawV) continue;
    if (/password=|passwd=/i.test(rawV)) continue;
    if (/^authorization$/i.test(k) && /^basic\s/i.test(rawV)) continue;
    if (/^(host|content-length|connection|transfer-encoding)$/i.test(k)) continue;
    const canon = /^authorization$/i.test(k) ? "Authorization" : /^cookie$/i.test(k) ? "Cookie" : k;
    if (out[canon]) continue;
    out[canon] = rawV.slice(0, 4096);
  }
  return out;
}

function cleanCookies(input: unknown): CookiePointer[] | undefined {
  if (!Array.isArray(input)) return undefined;
  const out: CookiePointer[] = [];
  for (const item of input) {
    if (out.length >= 30) break;
    if (!item || typeof item !== "object") continue;
    const name = String((item as { name?: unknown }).name || "").slice(0, 120);
    const domain = String((item as { domain?: unknown }).domain || "").slice(0, 200);
    const path = (item as { path?: unknown }).path;
    if (!name || !domain) continue;
    const row: CookiePointer = { name, domain };
    if (typeof path === "string" && path.startsWith("/")) row.path = path.slice(0, 200);
    out.push(row);
  }
  return out.length ? out : undefined;
}

/** Drops passwords, private URLs, and write requests. Cookie values stay in the Cookie header, not in the pointer list. */
export function sanitizeRecipe(input: unknown): SanitizedRecipe | null {
  if (!input || typeof input !== "object") return null;
  const src = input as { url?: unknown; method?: unknown; headers?: unknown; body?: unknown; cookies?: unknown };
  const url = typeof src.url === "string" ? src.url.trim() : "";
  if (!publicHttps(url) || /password|passwd/i.test(url)) return null;
  let parsed: URL;
  try { parsed = new URL(url); } catch { return null; }
  if (mutatingPath(parsed.pathname)) return null;
  const method = String(src.method || "GET").toUpperCase();
  if (method !== "GET" && method !== "HEAD" && method !== "POST") return null;
  const headers = cleanHeaders(src.headers);
  if (!headers || !hasAuth(headers)) return null;
  let body: string | undefined;
  if (typeof src.body === "string" && src.body && method === "POST") {
    if (src.body.length > 8192 || mutatingBody(src.body)) return null;
    body = src.body;
  }
  const recipe: CheckRecipe = { url, method, headers };
  if (body) recipe.body = body;
  const cookies = cleanCookies(src.cookies);
  if (cookies) recipe.cookies = cookies;
  const authExtra = Object.keys(headers).filter(k => /^x-(auth|access-token|session|token)/i.test(k)).sort().map(k => headers[k]);
  const key = sha([method, url, headers.Authorization || "", headers.Cookie || "", ...authExtra].join("\n"));
  return { recipe, key };
}

type Acc = { counts: Record<string, number>; ids: string[]; texts: string[] };

function walk(node: unknown, depth: number, acc: Acc, inArray = false): void {
  if (depth > 6 || node == null) return;
  if (Array.isArray(node)) {
    for (const item of node.slice(0, 30)) walk(item, depth + 1, acc, true);
    return;
  }
  if (typeof node !== "object") return;
  for (const [key, val] of Object.entries(node as Record<string, unknown>)) {
    if (VOLATILE.test(key)) continue;
    if (typeof val === "number" && Number.isFinite(val) && COUNT_KEY.test(key)) {
      acc.counts[key] = val;
      continue;
    }
    // Bare "id" is only meaningful on a list item. A lone id is often a request id that changes every call.
    if ((typeof val === "string" || typeof val === "number") && (STRONG_ID.test(key) || (inArray && /^id$/i.test(key)))) {
      const s = String(val).slice(0, 80);
      if (s && !/^\d{10,13}$/.test(s) && acc.ids.length < 80) acc.ids.push(s);
      continue;
    }
    if (typeof val === "string" && TEXT_KEY.test(key)) {
      const t = val.trim().slice(0, 160);
      if (t && acc.texts.length < 8) acc.texts.push(t);
      continue;
    }
    if (val && typeof val === "object") walk(val, depth + 1, acc, false);
  }
}

function stripVolatile(node: unknown, depth = 0): unknown {
  if (depth > 6 || node == null) return null;
  if (typeof node === "string") return node.replace(/\d{4}-\d{2}-\d{2}T[\d:.Z+-]+/g, "").slice(0, 200);
  if (typeof node === "number" || typeof node === "boolean") return node;
  if (Array.isArray(node)) return node.slice(0, 30).map(x => stripVolatile(x, depth + 1));
  if (typeof node === "object") {
    const out: Record<string, unknown> = {};
    for (const k of Object.keys(node as object).sort()) {
      if (/^id$/i.test(k)) continue;
      if (VOLATILE.test(k)) continue;
      out[k] = stripVolatile((node as Record<string, unknown>)[k], depth + 1);
    }
    return out;
  }
  return null;
}

function previewFrom(counts: Record<string, number>, texts: string[]): string {
  const nums = Object.values(counts);
  if (nums.length) {
    const n = Math.max(...nums);
    if (n > 0) return n === 1 ? "1 unread" : n + " unread";
  }
  if (texts.length) return texts[0].slice(0, 160);
  return "New activity";
}

/** Stable extract of unread counts and message ids. Timestamps and request ids do not change it. */
export function responseDigest(body: string, contentType: string): { digest: string; preview: string } {
  const trimmed = body.length > 262144 ? body.slice(0, 262144) : body;
  const jsonish = /json/i.test(contentType) || /^\s*[[{]/.test(trimmed);
  let data: unknown = null;
  if (jsonish) {
    try { data = JSON.parse(trimmed); } catch { data = null; }
  }
  if (data && typeof data === "object") {
    const acc: Acc = { counts: {}, ids: [], texts: [] };
    walk(data, 0, acc);
    const ids = [...new Set(acc.ids)].sort().slice(0, 40);
    const counts: Record<string, number> = {};
    for (const k of Object.keys(acc.counts).sort()) counts[k] = acc.counts[k];
    if (Object.keys(counts).length || ids.length) {
      return { digest: sha(JSON.stringify({ counts, ids })), preview: previewFrom(counts, acc.texts) };
    }
    return { digest: sha(JSON.stringify(stripVolatile(data))), preview: acc.texts[0] || "New activity" };
  }
  const text = trimmed.replace(/\d{4}-\d{2}-\d{2}T[\d:.Z+-]+/g, "").replace(/\b\d{10,13}\b/g, "").slice(0, 8000);
  return { digest: sha(text), preview: "New activity" };
}

function looksLoggedOut(body: string): boolean {
  const head = body.slice(0, 500).toLowerCase();
  if (/"status"\s*:\s*"ok"/.test(head)) return false;
  return /login_required|invalid_session|session_expired|"unauthorized"|not_authenticated/.test(head);
}

export function interpretReplay(status: number, body: string, contentType: string, previous?: string): ReplayDecision {
  if (status === 401 || status === 403) return { action: "reopen" };
  if (status === 429) return { action: "throttle" };
  if (status < 200 || status >= 300) return { action: "skip" };
  if (looksLoggedOut(body)) return { action: "reopen" };
  const { digest, preview } = responseDigest(body, contentType);
  if (!previous) return { action: "baseline", digest };
  if (previous === digest) return { action: "same", digest };
  return { action: "notify", digest, preview };
}

export async function replayRecipe(recipe: CheckRecipe, previous?: string): Promise<ReplayDecision> {
  if (!sanitizeRecipe(recipe)) return { action: "skip" };
  let r: Response;
  try {
    r = await fetch(recipe.url, {
      method: recipe.method,
      headers: recipe.headers,
      body: recipe.method === "GET" || recipe.method === "HEAD" ? undefined : recipe.body,
      redirect: "manual",
      signal: AbortSignal.timeout(15000),
    });
  } catch {
    return { action: "skip" };
  }
  const raw = await r.text().catch(() => "");
  return interpretReplay(r.status, raw, r.headers.get("content-type") || "", previous);
}

export function checkState(app: {
  method: string;
  expired?: boolean;
  backoffUntil?: number;
  networkStyle?: string;
  recipe?: unknown;
  sessionid?: string;
  bearer?: string;
}, instagram: boolean, now = Date.now()): CheckState {
  if (app.method !== "cloud") return "off";
  const backoff = app.backoffUntil ? app.backoffUntil - now : 0;
  if (backoff > 86400e3) return "paused";
  if (app.expired) return "reopen";
  if (backoff > 0) return "resting";
  if (instagram) return (app.sessionid || app.bearer) ? "active" : "waiting";
  if (app.networkStyle === "websocket" && !app.recipe) return "unsupported";
  if (app.recipe) return "active";
  return "waiting";
}

export function describeCheck(state: CheckState, instagram: boolean): string {
  switch (state) {
    case "paused": return "Paused.";
    case "resting": return instagram
      ? "Instagram is rate-limiting. Checking pauses for a few minutes."
      : "The app is rate-limiting. Checking pauses for a few minutes.";
    case "reopen": return instagram
      ? "Instagram sign-in expired. Open Instagram (signed by Assign) once to reconnect."
      : "Sign-in expired. Open the app once so Assign can capture a fresh session.";
    case "unsupported":
      return "This app only stays connected with a live socket (Messenger, WhatsApp, Discord style). Assign Web can't check it while it's closed.";
    case "waiting": return instagram
      ? "Waiting: open Instagram (signed by Assign) once so Assign Web can start checking."
      : "Waiting: open the app and sign in once so Assign Web can start checking.";
    case "active":
      return "Checked about once a minute, including while the app is closed. Alerts arrive through ntfy.";
    default: return "";
  }
}

/** Stores a captured recipe or a socket-only note. A new recipe clears an expired session. The same recipe does not reset the baseline. */
export function applyCapture<T extends RecipeApp>(app: T, input: unknown, now: number): { ok: true; kind: "recipe" | "socket" } | { ok: false; error: string } {
  const body = (input && typeof input === "object") ? input as Record<string, unknown> : {};
  if (body.networkStyle === "websocket" && (body.recipe == null || body.recipe === false)) {
    if (!app.recipe) app.networkStyle = "websocket";
    app.updatedAt = now;
    return { ok: true, kind: "socket" };
  }
  const clean = sanitizeRecipe(body.recipe);
  if (!clean) return { ok: false, error: "recipe rejected" };
  const changed = clean.key !== app.recipeKey;
  app.recipe = clean.recipe;
  app.recipeKey = clean.key;
  app.networkStyle = "http";
  app.recipeAt = now;
  app.sessionAt = now;
  app.updatedAt = now;
  if (changed) {
    app.digest = undefined;
    app.expired = false;
    app.expiredNotified = false;
    app.backoffUntil = undefined;
    app.backoffNotified = false;
  }
  if (app.method === "off" || app.method === "normal") app.method = "cloud";
  if (typeof body.name === "string" && body.name.trim()) app.name = body.name.trim().slice(0, 80);
  return { ok: true, kind: "recipe" };
}
