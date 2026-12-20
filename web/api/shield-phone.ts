// Per-phone Assign Shield verification switch (2.13.25, shortened in 2.13.26).
//   POST /api/shield-phone  {"id":"<32 hex>","action":"allow"|"install"|"block"|"status"}
// allow:   manual button. PPQ hosts resolve for this phone id only, for at most 3 minutes.
// install: opened automatically by Assign just before a developer-certificate install, at most 2 minutes.
//          If a window is already open for longer, it is kept (never shortened by a new install).
// Both end 45 seconds after the server answers this phone's first real PPQ lookup inside the window.
// block:   PPQ hosts are blocked again now.
// The phone id is a secret random value that only that phone's Shield profile carries.
import { MANUAL_ALLOW_MS, INSTALL_ALLOW_MS, blobStore, validPhoneId, forgetMemo, readWindow, effectiveEnd, openWindow, closeWindow } from "./_lib/shieldphone.js";

export async function POST(req: Request) {
  const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
  let body: { id?: string; action?: string };
  try { body = await req.json(); } catch { return json({ error: "bad request" }, 400); }
  const id = typeof body.id === "string" ? body.id.toLowerCase() : "";
  if (!validPhoneId(id)) return json({ error: "bad phone id" }, 400);
  const action = body.action ?? "status";
  const now = Date.now();
  try {
    if (action === "allow") await openWindow(id, blobStore, MANUAL_ALLOW_MS, now);
    else if (action === "install") {
      const cur = await blobStore.get(id);
      // Don't restart the countdown or cut short a window that is already open for longer.
      if (!(effectiveEnd(cur) > now + INSTALL_ALLOW_MS)) await openWindow(id, blobStore, INSTALL_ALLOW_MS, now);
    }
    else if (action === "block") await closeWindow(id, blobStore, now);
    else if (action !== "status") return json({ error: "bad action" }, 400);
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : "storage error" }, 503);
  }
  forgetMemo(id);
  const w = await readWindow(id, blobStore, Date.now());
  const end = effectiveEnd(w);
  const left = Math.max(0, Math.ceil((end - Date.now()) / 1000));
  return json({
    allowed: left > 0, secondsLeft: left,
    allowSeconds: MANUAL_ALLOW_MS / 1000, installSeconds: INSTALL_ALLOW_MS / 1000,
    verified: left > 0 && w.seen > 0, version: 2,
  });
}
export const GET = () => new Response("POST only\n", { status: 405 });
