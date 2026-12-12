// Owner-only access: a passcode (SIGNER_PASSCODE env secret) exchanged for a signed, HttpOnly cookie.
import { json, isOwner } from "./_lib/http.js";
import { safeEqual, signToken } from "./_lib/crypto.js";
import { loadState } from "./_lib/store.js";
import { reqSid, deviceKey, appleKey } from "./_lib/fresh.js";

export async function GET(req: Request) {
  if (!isOwner(req)) return json({ owner: false });
  const sid = reqSid(req);
  const [apple, device] = sid ? await Promise.all([loadState<any>(appleKey(sid)), loadState<any>(deviceKey(sid))]) : [null, null];
  return json({
    owner: true,
    apple: apple ? { appleID: apple.session.appleID, team: apple.team?.name, teamId: apple.team?.teamId, free: apple.team?.isFree } : null,
    device: device ? { udid: device.udid, product: device.product, version: device.version } : null,
    dispatchConfigured: !!process.env.GITHUB_DISPATCH_TOKEN,
  });
}
export async function POST(req: Request) {
  const pass = process.env.SIGNER_PASSCODE || "";
  const { passcode } = (await req.json().catch(() => ({}))) as { passcode?: string };
  if (pass.length < 12) return json({ error: "SIGNER_PASSCODE is not set (or is shorter than 12 characters) in Vercel." }, 503);
  if (!passcode || !safeEqual(passcode, pass)) { await new Promise(r => setTimeout(r, 1500)); return json({ error: "Wrong passcode" }, 401); }
  const tok = signToken({ o: 1, exp: Date.now() + 7 * 864e5 });
  return json({ ok: true }, 200, { "set-cookie": "signer_auth=" + tok + "; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=604800" });
}
export async function DELETE() {
  return json({ ok: true }, 200, { "set-cookie": "signer_auth=; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=0" });
}
