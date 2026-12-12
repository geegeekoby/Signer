// Part of Assign (GPL-3.0-or-later). Apple ID sign-in against GrandSlam (SRP-6a, 2FA, app tokens).
// Protocol logic ported from Impactor's plume_core (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
// Passwords are used only in memory for the SRP exchange and are never logged or stored.
import crypto from "node:crypto";
import * as plist from "plist";
import { parseLoosePlist } from "./plistx.js";
import { appleFetch } from "./appletls.js";
import { anisetteHeaders, clientInfoHeader } from "./anisette.js";

import { bytes, hmac, srpProof, decryptSpd } from "./srp.js";
import { toBig, publicA } from "./srp.js";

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
  const d = parseLoosePlist(await res.text(), "Apple's sign-in reply") as any;
  return d.Response as Record<string, any>;
}
function checkStatus(r: Record<string, any>, step = "gsa") {
  const s = r.Status || r;
  // Logs only the step and Apple's status code: never usernames, passwords, keys or tokens.
  console.log("[gsa] " + step + " ec=" + (s.ec ?? 0) + (s.au ? " au=" + s.au : ""));
  if (s.ec && s.ec !== 0) throw new AppleError(s.ec, (s.em || "Unknown error") + " (Apple status " + s.ec + ")");
}

export async function srpLogin(rawUser: string, password: string): Promise<LoginResult> {
  // Sent exactly as typed (trimmed), the same string in init, complete and H(I), as Impactor, gsa.py and icloud-auth do.
  const user = rawUser.trim();
  let a: bigint, A: Buffer;
  do { a = toBig(crypto.randomBytes(32)); A = publicA(a); } while (A.length !== 256);
  const cpd = await anisetteHeaders({ cpd: true });
  const init = await gsaPost({ A2k: A, cpd, o: "init", ps: ["s2k", "s2k_fo"], u: user });
  checkStatus(init, "init");
  // plist returns <data> as Uint8Array, not Buffer: srpProof() normalises every byte input.
  if (!init.s || !init.B || typeof init.i !== "number" || typeof init.c !== "string") throw new AppleError(-1, "Apple's sign-in response was incomplete");
  const c: string = init.c;
  const { M1, M2, K } = srpProof(user, password, a, { s: init.s, B: init.B, i: init.i, sp: init.sp });
  const res = await gsaPost({ M1, c, cpd, o: "complete", u: user });
  checkStatus(res, "complete sp=" + (init.sp || "s2k"));
  if (!res.M2 || !bytes(res.M2, "M2").equals(M2)) throw new AppleError(-1, "Server proof did not verify");
  const spd = parseLoosePlist(decryptSpd(K, res.spd), "Apple's account data") as Spd;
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
  let d: any; try { d = parseLoosePlist(await r.text(), "Apple's code check"); } catch { throw new AppleError(-1, "That verification code was not accepted."); }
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
  const dict = parseLoosePlist(Buffer.concat([d.update(ct), d.final()]), "Apple's app token") as any;
  const token = dict?.t?.[app]?.token;
  if (!token) throw new AppleError(-1, "Apple returned no app token");
  return token;
}
