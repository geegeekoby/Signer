import { verifyToken } from "./crypto.js";
import { netReason } from "./net.js";
export const json = (data: unknown, status = 200, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...headers } });
export function cookie(req: Request, name: string): string | null {
  const m = (req.headers.get("cookie") || "").match(new RegExp("(?:^|; )" + name + "=([^;]*)"));
  return m ? decodeURIComponent(m[1]) : null;
}
export const isOwner = (req: Request) => !!verifyToken<{ exp: number; o: 1 }>(cookie(req, "signer_auth"));
export const origin = (req: Request) => { const u = new URL(req.url); return u.protocol + "//" + u.host; };
export function errMsg(e: unknown) {
  if (!(e instanceof Error)) return String(e);
  const c = (e as any).cause;
  if (e.message === "fetch failed") return "Network request failed: " + netReason(e);
  return c ? e.message + " (" + (c.code || c.message || c) + ")" : e.message;
}
