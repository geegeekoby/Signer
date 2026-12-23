// UDID capture via an (unsigned) Profile Service enrollment. iOS posts the device attributes back here.
// The device is stored under the page-load id (sid) that asked for the profile, so it only counts for that page load.
import crypto from "node:crypto";
import * as plist from "plist";
import { json, isOwner, origin } from "./_lib/http.js";
import { saveState } from "./_lib/store.js";
import { makeEnrollToken, enrollSid, expiredPage, extractPlist } from "./_lib/enroll.js";
import { reqSid, deviceKey } from "./_lib/fresh.js";

export async function GET(req: Request) {
  const url = new URL(req.url);
  // The signed-in page asks for a token it can put in the link (a link tap may not carry the session cookie).
  if (url.searchParams.get("token") === "1") {
    if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
    const sid = reqSid(req);
    if (!sid) return json({ error: "This page is out of date. Reload it and try again." }, 400);
    return json({ token: makeEnrollToken(Date.now(), sid) });
  }
  // The Assign app's "Get UDID" button (2.13.34+): no sign-in and no page-load id. iOS posts the device
  // attributes back here and the reply redirects straight into the app (assign://udid?value=<UDID>).
  if (url.searchParams.get("app") === "1") {
    const cb = origin(req) + "/api/udid?app=1";
    return profileResponse(cb);
  }
  const t = url.searchParams.get("t");
  const sid = enrollSid(t);
  if (typeof sid !== "string") return expiredPage(); // invalid, expired, or issued without a page-load id
  const cb = origin(req) + "/api/udid?t=" + encodeURIComponent(t!);
  return profileResponse(cb);
}

function profileResponse(cb: string) {
  const profile = plist.build({
    PayloadContent: { URL: cb, DeviceAttributes: ["UDID", "PRODUCT", "VERSION"] },
    PayloadOrganization: "Assign", PayloadDisplayName: "Assign – read device ID",
    PayloadDescription: "Lets your Assign page read this iPhone's UDID so Apple can register it for signing. Nothing is installed.",
    PayloadVersion: 1, PayloadUUID: crypto.randomUUID().toUpperCase(), PayloadIdentifier: "com.geegeekoby.assign.udid", PayloadType: "Profile Service",
  } as any);
  return new Response(profile, { headers: { "content-type": "application/x-apple-aspen-config", "content-disposition": 'attachment; filename="assign-udid.mobileconfig"', "cache-control": "no-store" } });
}

export async function POST(req: Request) {
  // iOS's profile installer posts here without any cookies: only the token in the URL authorises it.
  if (new URL(req.url).searchParams.get("app") === "1") {
    const xml = extractPlist(Buffer.from(await req.arrayBuffer()));
    if (!xml) return new Response("bad request", { status: 400 });
    let d: any;
    try { d = plist.parse(xml); } catch { return new Response("bad request", { status: 400 }); }
    const udid = String(d.UDID ?? "").trim().toUpperCase();
    if (!/^([0-9A-F]{8}-[0-9A-F]{16}|[0-9A-F]{40})$/.test(udid)) return new Response("no udid", { status: 400 });
    // Nothing is stored: the UDID only goes back to the iPhone that sent it, via the app's URL scheme.
    return new Response(null, { status: 301, headers: { location: "assign://udid?value=" + encodeURIComponent(udid), "cache-control": "no-store" } });
  }
  const t = new URL(req.url).searchParams.get("t");
  const sid = enrollSid(t);
  if (typeof sid !== "string") return new Response("This enrollment link has expired. Reload Assign Web and try again.", { status: 403 });
  const xml = extractPlist(Buffer.from(await req.arrayBuffer()));
  if (!xml) return new Response("bad request", { status: 400 });
  let d: any;
  try { d = plist.parse(xml); } catch { return new Response("bad request", { status: 400 }); }
  if (!d.UDID || !/^[0-9A-Fa-f-]{8,64}$/.test(String(d.UDID))) return new Response("no udid", { status: 400 });
  await saveState(deviceKey(sid), { udid: String(d.UDID), product: d.PRODUCT ? String(d.PRODUCT) : undefined, version: d.VERSION ? String(d.VERSION) : undefined, at: Date.now() });
  return new Response(null, { status: 301, headers: { location: origin(req) + "/?udid=registered&sid=" + sid, "cache-control": "no-store" } });
}
