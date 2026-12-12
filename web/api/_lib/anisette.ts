// Part of Assign (GPL-3.0-or-later). Anisette v3 client (v1 fallback). Protocol ported from
// Impactor's omnisette (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
// Public anisette servers come and go, so a list is tried in order with short per-step timeouts and the first one that works is remembered.
import crypto from "node:crypto";
import * as plist from "plist";
import { appleFetch } from "./appletls.js";
import { loadState, saveState } from "./store.js";
import { NetStepError, hostOf, netReason, stepFetch } from "./net.js";

/** Public servers checked from Vercel (iad1) on 12 Dec 2026: stikstore and xu30 answered both v3 and v1; sidestore.io timed out. Order matters: tried top to bottom. */
export const DEFAULT_SERVERS = ["https://ani.stikstore.app", "https://ani.xu30.top", "https://ani.sidestore.io"];
/** ANISETTE_URL may hold one URL or a comma-separated list; it is always tried first. */
export function serverList(env: string | undefined = process.env.ANISETTE_URL, last?: string): string[] {
  const clean = (s: string) => s.trim().replace(/\/+$/, "");
  const out: string[] = [];
  for (const s of [...(env ? env.split(",") : []), ...(last ? [last] : []), ...DEFAULT_SERVERS].map(clean)) if (/^https?:\/\//.test(s) && !out.includes(s)) out.push(s);
  return out;
}
const LOOKUP_CLIENT_INFO = "<MacBookPro13,2> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
const T_INFO = 5000, T_HEADERS = 8000, T_PROVISION = 20000, TOTAL_BUDGET = 25000;
// adiPB is stored per server host: a provisioning session only works with the server that made it.
type State = { identifier: string; adiPB?: Record<string, string>; server?: string };
type Info = { client_info: string; user_agent: string };

const sha256hex = (b: Buffer) => crypto.createHash("sha256").update(b).digest("hex");
const localUserID = (id: Buffer) => sha256hex(id).toUpperCase();
function deviceID(id: Buffer) { const h = id.toString("hex"); return [h.slice(0,8),h.slice(8,12),h.slice(12,16),h.slice(16,20),h.slice(20,32)].join("-").toUpperCase(); }
const clientTime = () => new Date().toISOString().replace(/\.\d{3}Z$/, "Z");

let cache: { at: number; h: Record<string, string> } | null = null;
let lastGood: string | undefined;

export class AnisetteError extends Error {
  constructor(public failures: { host: string; message: string }[]) {
    super("Couldn't get anisette data from any server. " + failures.map(f => f.message).join("; ") + ". Try again in a minute, or set ANISETTE_URL in Vercel to a server that works.");
  }
}

async function baseHeaders(): Promise<Record<string, string>> {
  if (cache && Date.now() - cache.at < 60_000) return cache.h;
  const started = Date.now();
  const failures: { host: string; message: string }[] = [];
  for (const server of serverList(process.env.ANISETTE_URL, lastGood)) {
    if (Date.now() - started > TOTAL_BUDGET) { failures.push({ host: hostOf(server), message: hostOf(server) + ": skipped (out of time)" }); continue; }
    try { const h = await fromServer(server); lastGood = server; cache = { at: Date.now(), h }; return h; }
    catch (e) { failures.push({ host: hostOf(server), message: e instanceof NetStepError ? e.message.replace("Couldn't reach ", "") : hostOf(server) + ": " + netReason(e) }); }
  }
  throw new AnisetteError(failures);
}

/** v3 first (our own device identity), then the plain v1 GET some servers offer. Throws the v3 error if both fail. */
async function fromServer(server: string): Promise<Record<string, string>> {
  try { return await v3(server); }
  catch (e) {
    // If the very first v3 request timed out the host is unreachable, so v1 would only burn another timeout.
    if (e instanceof NetStepError && e.step.endsWith("(v3)") && e.reason === "timed out") throw e;
    try { return await v1(server); } catch { throw e; }
  }
}

async function v1(server: string) {
  const r = await stepFetch(fetch as any, server, "the anisette server (v1)", T_INFO);
  let d: Record<string, unknown>;
  try { d = (await r.json()) as Record<string, unknown>; } catch { throw new NetStepError(hostOf(server), "the anisette server (v1)", "returned something that isn't JSON"); }
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(d)) if (typeof v === "string") out[k] = v;
  if (!out["X-Apple-I-MD"]) throw new NetStepError(hostOf(server), "the anisette server (v1)", "no X-Apple-I-MD in its reply");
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

async function provision(server: string, info: Info, id: Buffer): Promise<string> {
  const lookup = plist.parse(await (await appleFetch("https://gsa.apple.com/grandslam/GsService2/lookup", { headers: appleHeaders(info, LOOKUP_CLIENT_INFO, id) }, "Apple's lookup service")).text()) as any;
  const startURL = lookup.urls.midStartProvisioning, endURL = lookup.urls.midFinishProvisioning;
  const host = hostOf(server);
  const ws = new WebSocket(server.replace(/^http/, "ws") + "/v3/provisioning_session");
  return await new Promise<string>((resolve, reject) => {
    const timer = setTimeout(() => { try { ws.close(); } catch {} reject(new NetStepError(host, "the anisette server (provisioning)", "timed out")); }, T_PROVISION);
    const fail = (e: Error) => { clearTimeout(timer); try { ws.close(); } catch {} reject(e); };
    ws.onerror = () => fail(new NetStepError(host, "the anisette server (provisioning)", "websocket error"));
    ws.onmessage = async (ev) => {
      try {
        const msg = JSON.parse(String(ev.data));
        switch (msg.result) {
          case "GiveIdentifier": ws.send(JSON.stringify({ identifier: id.toString("base64") })); break;
          case "GiveStartProvisioningData": {
            const r = plist.parse(await (await appleFetch(startURL, { method: "POST", headers: appleHeaders(info, info.client_info, id), body: plistBody({}) }, "Apple's provisioning service")).text()) as any;
            ws.send(JSON.stringify({ spim: r.Response.spim })); break;
          }
          case "GiveEndProvisioningData": {
            const r = plist.parse(await (await appleFetch(endURL, { method: "POST", headers: appleHeaders(info, info.client_info, id), body: plistBody({ cpim: msg.cpim }) }, "Apple's provisioning service")).text()) as any;
            ws.send(JSON.stringify({ ptm: r.Response.ptm, tk: r.Response.tk })); break;
          }
          case "ProvisioningSuccess": clearTimeout(timer); ws.close(); resolve(msg.adi_pb); break;
          case "Timeout": case "InvalidIdentifier": case "StartProvisioningError": case "EndProvisioningError": case "NonStandard":
            fail(new NetStepError(host, "the anisette server (provisioning)", String(msg.message || msg.result)));
        }
      } catch (e) { fail(e as Error); }
    };
  });
}

async function getHeaders(server: string, info: Info, st: State, adiPB: string) {
  const r = await stepFetch(fetch as any, server + "/v3/get_headers", "the anisette server (headers)", T_HEADERS, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ identifier: st.identifier, adi_pb: adiPB }) });
  const d = (await r.json().catch(() => ({}))) as any;
  if (d.result !== "Headers") throw new NetStepError(hostOf(server), "the anisette server (headers)", String(d.message || d.result || "HTTP " + r.status));
  const id = Buffer.from(st.identifier, "base64");
  return {
    "X-Apple-I-Client-Time": clientTime(), "X-Apple-I-SRL-NO": "0", "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US",
    "X-Apple-I-MD-RINFO": d["X-Apple-I-MD-RINFO"] || "17106176", "X-Apple-I-MD-LU": localUserID(id), "X-Mme-Device-Id": deviceID(id),
    "X-Apple-I-MD": d["X-Apple-I-MD"], "X-Apple-I-MD-M": d["X-Apple-I-MD-M"], "X-Mme-Client-Info": info.client_info,
  } as Record<string, string>;
}

/** Brings stored state from older versions (one server, one adiPB string) into the per-host shape. */
export function normaliseState(st: any): State {
  if (!st || typeof st.identifier !== "string") return { identifier: crypto.randomBytes(16).toString("base64"), adiPB: {} };
  const adiPB: Record<string, string> = typeof st.adiPB === "string" ? (st.server ? { [hostOf(st.server)]: st.adiPB } : {}) : { ...(st.adiPB || {}) };
  return { identifier: st.identifier, adiPB };
}

async function v3(server: string) {
  const host = hostOf(server);
  const infoRes = await stepFetch(fetch as any, server + "/v3/client_info", "the anisette server (v3)", T_INFO);
  const info = (await infoRes.json().catch(() => null)) as Info | null;
  if (!info?.client_info) throw new NetStepError(host, "the anisette server (v3)", "no client_info in its reply (HTTP " + infoRes.status + ")");
  const st = normaliseState(await loadState<State>("anisette"));
  const map = st.adiPB!;
  const provisionAndSave = async () => { map[host] = await provision(server, info, Buffer.from(st.identifier, "base64")); await saveState("anisette", st); };
  if (!map[host]) await provisionAndSave();
  try { return await getHeaders(server, info, st, map[host]); }
  catch (e) {
    if (!String(e).includes("-45061")) throw e;
    await provisionAndSave();
    return getHeaders(server, info, st, map[host]);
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
