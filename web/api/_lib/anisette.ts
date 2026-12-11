// Part of Signer (GPL-3.0-or-later). Anisette v3 client (v1 fallback). Protocol ported from
// Impactor's omnisette (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
import crypto from "node:crypto";
import * as plist from "plist";
import { appleFetch } from "./appletls.js";
import { loadState, saveState } from "./store.js";

const SERVER = (process.env.ANISETTE_URL || "https://ani.sidestore.io").replace(/\/+$/, "");
const LOOKUP_CLIENT_INFO = "<MacBookPro13,2> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
type State = { identifier: string; adiPB?: string; server: string };
type Info = { client_info: string; user_agent: string };

const sha256hex = (b: Buffer) => crypto.createHash("sha256").update(b).digest("hex");
const localUserID = (id: Buffer) => sha256hex(id).toUpperCase();
function deviceID(id: Buffer) { const h = id.toString("hex"); return [h.slice(0,8),h.slice(8,12),h.slice(12,16),h.slice(16,20),h.slice(20,32)].join("-").toUpperCase(); }
const clientTime = () => new Date().toISOString().replace(/\.\d{3}Z$/, "Z");

let cache: { at: number; h: Record<string, string> } | null = null;

async function baseHeaders(): Promise<Record<string, string>> {
  if (cache && Date.now() - cache.at < 60_000) return cache.h;
  let h: Record<string, string>;
  try { h = await v3(); } catch (e) {
    try { h = await v1(); } catch { throw e; }
  }
  cache = { at: Date.now(), h };
  return h;
}

async function v1() {
  const r = await fetch(SERVER);
  const d = (await r.json()) as Record<string, unknown>;
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(d)) if (typeof v === "string") out[k] = v;
  if (!out["X-Apple-I-MD"]) throw new Error("anisette v1: no X-Apple-I-MD");
  return out;
}

function appleHeaders(info: Info, clientInfo: string, id: Buffer): Record<string, string> {
  return {
    "X-Mme-Client-Info": clientInfo, "User-Agent": info.user_agent, "Content-Type": "text/x-xml-plist",
    "X-Apple-I-MD-LU": localUserID(id), "X-Mme-Device-Id": deviceID(id), "X-Apple-I-Client-Time": clientTime(),
    "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US",
  };
}
const plistBody = (req: Record<string, unknown>) => plist.build({ Header: {}, Request: req } as any);

async function provision(info: Info, id: Buffer): Promise<string> {
  const lookup = plist.parse(await (await appleFetch("https://gsa.apple.com/grandslam/GsService2/lookup", { headers: appleHeaders(info, LOOKUP_CLIENT_INFO, id) })).text()) as any;
  const startURL = lookup.urls.midStartProvisioning, endURL = lookup.urls.midFinishProvisioning;
  const ws = new WebSocket(SERVER.replace(/^http/, "ws") + "/v3/provisioning_session");
  return await new Promise<string>((resolve, reject) => {
    const timer = setTimeout(() => { ws.close(); reject(new Error("anisette provisioning timed out")); }, 30_000);
    const fail = (e: Error) => { clearTimeout(timer); try { ws.close(); } catch {} reject(e); };
    ws.onerror = () => fail(new Error("anisette websocket error"));
    ws.onmessage = async (ev) => {
      try {
        const msg = JSON.parse(String(ev.data));
        switch (msg.result) {
          case "GiveIdentifier": ws.send(JSON.stringify({ identifier: id.toString("base64") })); break;
          case "GiveStartProvisioningData": {
            const r = plist.parse(await (await appleFetch(startURL, { method: "POST", headers: appleHeaders(info, info.client_info, id), body: plistBody({}) })).text()) as any;
            ws.send(JSON.stringify({ spim: r.Response.spim })); break;
          }
          case "GiveEndProvisioningData": {
            const r = plist.parse(await (await appleFetch(endURL, { method: "POST", headers: appleHeaders(info, info.client_info, id), body: plistBody({ cpim: msg.cpim }) })).text()) as any;
            ws.send(JSON.stringify({ ptm: r.Response.ptm, tk: r.Response.tk })); break;
          }
          case "ProvisioningSuccess": clearTimeout(timer); ws.close(); resolve(msg.adi_pb); break;
          case "Timeout": case "InvalidIdentifier": case "StartProvisioningError": case "EndProvisioningError": case "NonStandard":
            fail(new Error("anisette: " + (msg.message || msg.result)));
        }
      } catch (e) { fail(e as Error); }
    };
  });
}

async function getHeaders(info: Info, st: State) {
  const r = await fetch(SERVER + "/v3/get_headers", { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ identifier: st.identifier, adi_pb: st.adiPB }) });
  const d = (await r.json()) as any;
  if (d.result !== "Headers") throw new Error("anisette get_headers: " + (d.message || d.result));
  const id = Buffer.from(st.identifier, "base64");
  return {
    "X-Apple-I-Client-Time": clientTime(), "X-Apple-I-SRL-NO": "0", "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US",
    "X-Apple-I-MD-RINFO": d["X-Apple-I-MD-RINFO"] || "17106176", "X-Apple-I-MD-LU": localUserID(id), "X-Mme-Device-Id": deviceID(id),
    "X-Apple-I-MD": d["X-Apple-I-MD"], "X-Apple-I-MD-M": d["X-Apple-I-MD-M"], "X-Mme-Client-Info": info.client_info,
  } as Record<string, string>;
}

async function v3() {
  const info = (await (await fetch(SERVER + "/v3/client_info")).json()) as Info;
  let st = await loadState<State>("anisette");
  if (!st || st.server !== SERVER) st = { identifier: crypto.randomBytes(16).toString("base64"), server: SERVER };
  if (!st.adiPB) { st.adiPB = await provision(info, Buffer.from(st.identifier, "base64")); await saveState("anisette", st); }
  try { return await getHeaders(info, st); }
  catch (e) {
    if (!String(e).includes("-45061")) throw e;
    st.adiPB = await provision(info, Buffer.from(st.identifier, "base64")); await saveState("anisette", st);
    return getHeaders(info, st);
  }
}

/** Headers in the shapes GrandSlam and developer services want (mirrors Impactor's generate_headers). */
export async function anisetteHeaders(o: { cpd?: boolean; clientInfo?: boolean; appInfo?: boolean }) {
  const h = { ...(await baseHeaders()) };
  let original: string | undefined;
  for (const k of Object.keys(h)) if (k.toLowerCase() === "x-mme-client-info") { original = h[k]; delete h[k]; }
  if (o.clientInfo && original) {
    const parts = original.split("<");
    if (parts.length > 3 && parts[3].includes(">")) parts[3] = "com.apple.AuthKit/1 (com.apple.akd/1.0)" + parts[3].slice(parts[3].indexOf(">"));
    h["X-Mme-Client-Info"] = parts.join("<");
  }
  if (o.appInfo) { h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"; h["X-Xcode-Version"] = "11.2 (11B41)"; }
  if (o.cpd) Object.assign(h, { bootstrap: "true", icscrec: "true", loc: "en_GB", pbe: "false", prkgen: "true", svct: "iCloud" });
  return h;
}
export async function clientInfoHeader() {
  return (await anisetteHeaders({ clientInfo: true }))["X-Mme-Client-Info"] || LOOKUP_CLIENT_INFO;
}
