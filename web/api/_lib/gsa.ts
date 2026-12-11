// Part of Assign (GPL-3.0-or-later). Apple ID sign-in against GrandSlam (SRP-6a, 2FA, app tokens).
// Protocol logic ported from Impactor's plume_core (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
// Passwords are used only in memory for the SRP exchange and are never logged or stored.
import crypto from "node:crypto";
import * as plist from "plist";
import { appleFetch } from "./appletls.js";
import { anisetteHeaders, clientInfoHeader } from "./anisette.js";

const N = BigInt("0xAC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73");
const g = 2n;
const H = (...b: Buffer[]) => crypto.createHash("sha256").update(Buffer.concat(b)).digest();
const hmac = (k: Buffer, ...d: Buffer[]) => { const h = crypto.createHmac("sha256", k); d.forEach(x => h.update(x)); return h.digest(); };
const toBuf = (n: bigint, pad = 0) => { let h = n.toString(16); if (h.length % 2) h = "0" + h; const b = Buffer.from(h, "hex"); return pad && b.length < pad ? Buffer.concat([Buffer.alloc(pad - b.length), b]) : b; };
const toBig = (b: Buffer) => BigInt("0x" + (b.toString("hex") || "0"));
function modpow(b: bigint, e: bigint, m: bigint) { let r = 1n; b %= m; while (e > 0n) { if (e & 1n) r = (r * b) % m; e >>= 1n; b = (b * b) % m; } return r; }

export class AppleError extends Error { constructor(public code: number, msg: string) { super(msg); } }

export type Spd = Record<string, any>;
export type GsaSession = { appleID: string; adsid: string; idmsToken: string; sk: string; c: string; fn?: string; ln?: string };
export type LoginResult = { state: "loggedIn" | "device2fa" | "sms2fa"; spd: Spd } | { state: "extra"; step: string; spd: Spd };

async function gsaPost(request: Record<string, unknown>) {
  const res = await appleFetch("https://gsa.apple.com/grandslam/GsService2", {
    method: "POST",
    headers: { "Content-Type": "text/x-xml-plist", Accept: "*/*", "User-Agent": "akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0", "X-MMe-Client-Info": await clientInfoHeader() },
    body: plist.build({ Header: { Version: "1.0.1" }, Request: request } as any),
  });
  if (!res.ok) throw new AppleError(res.status, "Apple sign-in request failed (HTTP " + res.status + ")");
  const d = plist.parse(await res.text()) as any;
  return d.Response as Record<string, any>;
}
function checkStatus(r: Record<string, any>) {
  const s = r.Status || r;
  if (s.ec && s.ec !== 0) throw new AppleError(s.ec, s.em || "Unknown error");
}

export async function srpLogin(rawUser: string, password: string): Promise<LoginResult> {
  const user = rawUser.trim().toLowerCase();
  let a: bigint, A: Buffer;
  do { a = toBig(crypto.randomBytes(32)); A = toBuf(modpow(g, a, N)); } while (A.length !== 256);
  const cpd = await anisetteHeaders({ cpd: true });
  const init = await gsaPost({ A2k: A, cpd, o: "init", ps: ["s2k", "s2k_fo"], u: user });
  checkStatus(init);
  const s: Buffer = init.s, Bb: Buffer = init.B, iters: number = init.i, c: string = init.c, sp: string = init.sp || "s2k";
  let digest = H(Buffer.from(password, "utf8"));
  if (sp === "s2k_fo") digest = Buffer.from(digest.toString("hex"), "utf8");
  const p = crypto.pbkdf2Sync(digest, s, iters, 32, "sha256");
  const nB = toBuf(N), B = toBig(Bb);
  if (B % N === 0n) throw new AppleError(-1, "Invalid server challenge");
  const k = toBig(H(nB, toBuf(g, nB.length)));
  const u = toBig(H(A, Bb));
  const x = toBig(H(s, H(Buffer.from(":"), p)));
  const kgx = (k * modpow(g, x, N)) % N;
  const S = modpow(((B % N) + N - kgx) % N, a + u * x, N);
  const K = H(toBuf(S));
  const hN = H(nB), hg = H(toBuf(g));
  const hx = Buffer.from(hN.map((v, i) => v ^ hg[i]));
  const M1 = H(hx, H(Buffer.from(user)), s, A, Bb, K);
  const M2 = H(A, M1, K);
  const res = await gsaPost({ M1, c, cpd, o: "complete", u: user });
  checkStatus(res);
  if (!res.M2 || !Buffer.from(res.M2).equals(M2)) throw new AppleError(-1, "Server proof did not verify");
  const key = hmac(K, Buffer.from("extra data key:"));
  const iv = hmac(K, Buffer.from("extra data iv:")).subarray(0, 16);
  const dc = crypto.createDecipheriv("aes-256-cbc", key, iv);
  const spd = plist.parse(Buffer.concat([dc.update(res.spd), dc.final()]).toString("utf8")) as Spd;
  spd.appleId ||= user;
  const st = res.Status || {};
  if (st.au === "trustedDeviceSecondaryAuth") return { state: "device2fa", spd };
  if (st.au === "secondaryAuth") return { state: "sms2fa", spd };
  if (st.au) return spd.t?.["com.apple.gs.idms.pet"]?.token ? { state: "loggedIn", spd } : { state: "extra", step: st.au, spd };
  return { state: "loggedIn", spd };
}

export function sessionFrom(spd: Spd): GsaSession {
  if (!spd.adsid || !spd.GsIdmsToken || !spd.sk || !spd.c) throw new AppleError(-1, "Apple's response was missing session data");
  return { appleID: spd.appleId, adsid: spd.adsid, idmsToken: spd.GsIdmsToken, sk: Buffer.from(spd.sk).toString("base64"), c: Buffer.from(spd.c).toString("base64"), fn: spd.fn, ln: spd.ln };
}

export type Identity = { adsid: string; token: string };
async function tfHeaders(id: Identity, jsonBody: boolean) {
  const h = await anisetteHeaders({ clientInfo: true, appInfo: true });
  return { ...h, "Content-Type": jsonBody ? "application/json" : "text/x-xml-plist", Accept: jsonBody ? "application/json" : "text/x-xml-plist",
    "User-Agent": "Xcode", "Accept-Language": "en-us", "X-Apple-Identity-Token": Buffer.from(id.adsid + ":" + id.token).toString("base64"), Loc: h["X-Apple-Locale"] || "en_US" };
}
export async function sendDeviceCode(id: Identity) {
  const r = await appleFetch("https://gsa.apple.com/auth/verify/trusteddevice", { headers: await tfHeaders(id, false) });
  if (!r.ok) throw new AppleError(r.status, "Couldn't send the code to your devices");
}
export async function trustedPhones(id: Identity): Promise<{ id: number; numberWithDialCode: string }[]> {
  try {
    const r = await appleFetch("https://gsa.apple.com/auth", { headers: await tfHeaders(id, true) });
    const d = (await r.json()) as any;
    return (d.trustedPhoneNumbers || []).map((p: any) => ({ id: p.id, numberWithDialCode: p.numberWithDialCode }));
  } catch { return []; }
}
export async function sendSMS(id: Identity, phoneId: number) {
  const r = await appleFetch("https://gsa.apple.com/auth/verify/phone", { method: "PUT", headers: await tfHeaders(id, true), body: JSON.stringify({ phoneNumber: { id: phoneId }, mode: "sms" }) });
  if (!r.ok) throw new AppleError(r.status, "Couldn't send the SMS code");
}
export async function verifyDeviceCode(id: Identity, code: string) {
  const r = await appleFetch("https://gsa.apple.com/grandslam/GsService2/validate", { headers: { ...(await tfHeaders(id, false)), "security-code": code } });
  let d: any; try { d = plist.parse(await r.text()); } catch { throw new AppleError(-1, "That verification code was not accepted."); }
  checkStatus(d);
}
export async function verifySMSCode(id: Identity, phoneId: number, code: string) {
  const r = await appleFetch("https://gsa.apple.com/auth/verify/phone/securitycode", { method: "POST", headers: await tfHeaders(id, true),
    body: JSON.stringify({ phoneNumber: { id: phoneId }, mode: "sms", securityCode: { code } }) });
  if (!r.ok) throw new AppleError(r.status, "That verification code was not accepted.");
}

export async function appToken(app: string, s: GsaSession): Promise<string> {
  const sk = Buffer.from(s.sk, "base64");
  const checksum = hmac(sk, Buffer.from("apptokens"), Buffer.from(s.adsid), Buffer.from(app));
  const cpd = await anisetteHeaders({ cpd: true });
  const res = await gsaPost({ app: [app], c: Buffer.from(s.c, "base64"), cpd, o: "apptokens", t: s.idmsToken, u: s.adsid, checksum });
  checkStatus(res);
  const et: Buffer = Buffer.from(res.et);
  if (et.subarray(0, 3).toString() !== "XYZ") throw new AppleError(-1, "Unknown app token format");
  const iv = et.subarray(3, 19), body = et.subarray(19), tag = body.subarray(body.length - 16), ct = body.subarray(0, body.length - 16);
  const d = crypto.createDecipheriv("aes-256-gcm", sk, iv); d.setAAD(Buffer.from("XYZ")); d.setAuthTag(tag);
  const dict = plist.parse(Buffer.concat([d.update(ct), d.final()]).toString("utf8")) as any;
  const token = dict?.t?.[app]?.token;
  if (!token) throw new AppleError(-1, "Apple returned no app token");
  return token;
}
