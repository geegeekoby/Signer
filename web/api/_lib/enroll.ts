// Part of Assign (GPL-3.0-or-later). Short-lived enrollment tokens for the device-ID profile.
// A plain <a> tap, a link opened in another browser context, or iOS's own Profile Service callback never carries the session cookie,
// so the profile download and the callback are authorised by a signed token in the URL instead. Tokens are scoped ("e": "udid") so a session token can't be used here.
import { signToken, verifyToken } from "./crypto.js";

export const ENROLL_TTL_MS = 15 * 60_000;

export function makeEnrollToken(now = Date.now(), sid?: string): string {
  return signToken({ e: "udid", exp: now + ENROLL_TTL_MS, ...(sid ? { sid } : {}) });
}
export function checkEnrollToken(t: string | null | undefined): boolean {
  return enrollSid(t) !== undefined;
}
/** undefined = invalid token; null = valid token without a page-load id (old link); otherwise the page-load id it was issued for. */
export function enrollSid(t: string | null | undefined): string | null | undefined {
  if (!t || t.length > 512) return undefined;
  try { const v = verifyToken<{ exp: number; e?: string; sid?: string }>(t); if (!v || v.e !== "udid") return undefined; return typeof v.sid === "string" && /^[0-9a-f]{32}$/.test(v.sid) ? v.sid : null; } catch { return undefined; }
}

/** Pulls the device attributes plist out of what iOS posts back (a PKCS#7/CMS envelope around an XML plist, or the bare plist). */
export function extractPlist(raw: Buffer): string | null {
  const s = raw.indexOf("<?xml"), e = raw.indexOf("</plist>");
  if (s >= 0 && e > s) return raw.subarray(s, e + 8).toString("utf8");
  const b = raw.indexOf("<plist"); const e2 = raw.indexOf("</plist>");
  if (b >= 0 && e2 > b) return raw.subarray(b, e2 + 8).toString("utf8");
  return null;
}

const page = (title: string, body: string, status: number) => new Response(
  "<!doctype html><meta name=viewport content='width=device-width'><title>" + title + "</title><body style='font-family:-apple-system;padding:24px'><h2>" + title + "</h2><p>" + body + "</p><p><a href='/'>Back to Assign Web</a></p>",
  { status, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
export const expiredPage = () => page("This link has expired", "Go back to Assign Web, reload the page and tap “Install device-ID profile” again. Each link is good for 15 minutes.", 403);
