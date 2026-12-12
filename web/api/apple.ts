// Apple ID sign-in. The password is held only in memory for the duration of each request and is never stored or logged.
// Between the password step and the 2FA step only Apple's short-lived identity token is kept (encrypted).
import { json, isOwner, errMsg } from "./_lib/http.js";
import { loadState, saveState, deleteState } from "./_lib/store.js";
import { reqSid, appleKey, pendingKey } from "./_lib/fresh.js";
import * as gsa from "./_lib/gsa.js";
import { DevClient } from "./_lib/dev.js";

export const maxDuration = 60;
type Pending = { appleID: string; adsid: string; token: string; method: "device" | "sms"; phoneId?: number; exp: number };

async function finish(spd: gsa.Spd, sid: string) {
  const session = gsa.sessionFrom(spd);
  const xcode = await gsa.appToken("com.apple.gs.xcode.auth", session);
  const teams = await new DevClient(session.adsid, xcode).listTeams();
  if (!teams.length) throw new Error("This Apple ID has no developer team. Sign in once at developer.apple.com to accept the terms.");
  const team = teams[0];
  await saveState(appleKey(sid), { session, xcode, team, at: Date.now() });
  await deleteState(pendingKey(sid));
  return json({ ok: true, appleID: session.appleID, team: team.name, free: team.isFree });
}

export async function POST(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  const body = (await req.json().catch(() => ({}))) as { action?: string; appleId?: string; password?: string; code?: string; phoneId?: number };
  const sid = reqSid(req);
  if (!sid) return json({ error: "This page is out of date. Reload it and try again." }, 400);
  try {
    if (body.action === "logout") { await deleteState(appleKey(sid)); await deleteState(pendingKey(sid)); return json({ ok: true }); }
    if (body.action === "sms") {
      const p = await loadState<Pending>(pendingKey(sid));
      if (!p || p.exp < Date.now()) return json({ error: "Start sign-in again" }, 400);
      const phoneId = Number(body.phoneId) || 1;
      await gsa.sendSMS({ adsid: p.adsid, token: p.token }, phoneId);
      await saveState(pendingKey(sid), { ...p, method: "sms", phoneId });
      return json({ ok: true, sent: "sms" });
    }
    const { appleId, password, code } = body;
    if (!appleId || !password) return json({ error: "Apple ID and password are required" }, 400);
    if (code) {
      const p = await loadState<Pending>(pendingKey(sid));
      if (!p || p.exp < Date.now() || p.appleID !== appleId.trim().toLowerCase()) return json({ error: "Code expired. Start sign-in again." }, 400);
      const id = { adsid: p.adsid, token: p.token };
      if (p.method === "sms") await gsa.verifySMSCode(id, p.phoneId || 1, code.trim());
      else await gsa.verifyDeviceCode(id, code.trim());
    }
    const r = await gsa.srpLogin(appleId, password);
    if (r.state === "loggedIn") return await finish(r.spd, sid);
    if (r.state === "extra") return json({ error: "Apple asked for an extra step (" + r.step + "). Sign in once at appleid.apple.com, then try again." }, 400);
    if (code) return json({ error: "Apple still wants a code. Try again." }, 400);
    const id = { adsid: r.spd.adsid, token: r.spd.GsIdmsToken };
    const phones = await gsa.trustedPhones(id);
    let method: "device" | "sms" = "device", phoneId: number | undefined;
    if (r.state === "device2fa") await gsa.sendDeviceCode(id);
    else { method = "sms"; phoneId = phones[0]?.id ?? 1; await gsa.sendSMS(id, phoneId); }
    await saveState(pendingKey(sid), { appleID: appleId.trim().toLowerCase(), ...id, method, phoneId, exp: Date.now() + 10 * 60_000 } satisfies Pending);
    return json({ needs2fa: true, method, phones });
  } catch (e) {
    return json({ error: errMsg(e) }, 400);
  }
}
