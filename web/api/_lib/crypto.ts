// Part of Assign (GPL-3.0-or-later). Encryption + signed tokens for the owner-only Assign web app.
import crypto from "node:crypto";

function secret(name = "SIGNER_SECRET"): Buffer {
  const s = process.env[name];
  if (!s || s.length < 32) throw new Error(name + " is not configured");
  return Buffer.from(s, "utf8");
}
const derive = (label: string, name?: string) => crypto.createHash("sha256").update(label + "|").update(secret(name)).digest();

export function seal(obj: unknown): Buffer {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv("aes-256-gcm", derive("enc"), iv);
  const ct = Buffer.concat([c.update(JSON.stringify(obj), "utf8"), c.final()]);
  return Buffer.concat([iv, ct, c.getAuthTag()]);
}
export function open<T>(buf: Buffer): T {
  const iv = buf.subarray(0, 12), tag = buf.subarray(buf.length - 16), ct = buf.subarray(12, buf.length - 16);
  const d = crypto.createDecipheriv("aes-256-gcm", derive("enc"), iv);
  d.setAuthTag(tag);
  return JSON.parse(Buffer.concat([d.update(ct), d.final()]).toString("utf8")) as T;
}
export function mac(data: string, keyName?: string): string {
  return crypto.createHmac("sha256", keyName ? derive("runner", keyName) : derive("mac")).update(data).digest("base64url");
}
export function safeEqual(a: string, b: string): boolean {
  const x = crypto.createHash("sha256").update(a).digest(), y = crypto.createHash("sha256").update(b).digest();
  return crypto.timingSafeEqual(x, y);
}
export function signToken(payload: Record<string, unknown>): string {
  const p = Buffer.from(JSON.stringify(payload)).toString("base64url");
  return p + "." + mac(p);
}
export function verifyToken<T extends { exp: number }>(tok: string | null | undefined): T | null {
  if (!tok) return null;
  const [p, m] = tok.split(".");
  if (!p || !m || !safeEqual(mac(p), m)) return null;
  const v = JSON.parse(Buffer.from(p, "base64url").toString()) as T;
  return v.exp > Date.now() ? v : null;
}
/** Token the GitHub runner sends back for a job: HMAC of the job id with SIGNER_RUNNER_SECRET (shared with GitHub as a repo secret). */
export const runnerToken = (jobId: string) =>
  crypto.createHmac("sha256", secret("SIGNER_RUNNER_SECRET")).update("job:" + jobId).digest("hex");
export const randomId = (n = 16) => crypto.randomBytes(n).toString("hex");
