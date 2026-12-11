// UDID capture via an (unsigned) Profile Service enrollment. iOS posts the device attributes back here.
import crypto from "node:crypto";
import * as plist from "plist";
import { json, isOwner, origin } from "./_lib/http.js";
import { signToken, verifyToken } from "./_lib/crypto.js";
import { saveState } from "./_lib/store.js";

export async function GET(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  const t = signToken({ u: 1, exp: Date.now() + 3600_000 });
  const profile = plist.build({
    PayloadContent: { URL: origin(req) + "/api/udid?t=" + encodeURIComponent(t), DeviceAttributes: ["UDID", "PRODUCT", "VERSION"] },
    PayloadOrganization: "Signer", PayloadDisplayName: "Signer – read device ID",
    PayloadDescription: "Lets your Signer page read this iPhone's UDID so Apple can register it for signing. Nothing is installed.",
    PayloadVersion: 1, PayloadUUID: crypto.randomUUID().toUpperCase(), PayloadIdentifier: "com.geegeekoby.signer.udid", PayloadType: "Profile Service",
  } as any);
  return new Response(profile, { headers: { "content-type": "application/x-apple-aspen-config", "content-disposition": 'attachment; filename="signer-udid.mobileconfig"', "cache-control": "no-store" } });
}

export async function POST(req: Request) {
  const t = new URL(req.url).searchParams.get("t");
  if (!verifyToken(t)) return new Response("expired", { status: 403 });
  const raw = Buffer.from(await req.arrayBuffer()).toString("latin1");
  const s = raw.indexOf("<?xml"), e = raw.indexOf("</plist>");
  if (s < 0 || e < 0) return new Response("bad request", { status: 400 });
  const d = plist.parse(raw.slice(s, e + 8)) as any;
  if (!d.UDID) return new Response("no udid", { status: 400 });
  await saveState("device", { udid: String(d.UDID), product: d.PRODUCT, version: d.VERSION, at: Date.now() });
  return new Response(null, { status: 301, headers: { location: origin(req) + "/?udid=done" } });
}
