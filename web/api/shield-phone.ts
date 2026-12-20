// Per-phone Assign Shield verification switch (2.13.25).
//   POST /api/shield-phone  {"id":"<32 hex>","action":"allow"|"block"|"status"}
// allow: PPQ hosts resolve for this phone id only, for 10 minutes. block: they are blocked again now.
// The phone id is a secret random value that only that phone's Shield profile carries.
import { ALLOW_MS, blobStore, validPhoneId, forgetMemo } from "./_lib/shieldphone.js";

export async function POST(req: Request) {
  const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
  let body: { id?: string; action?: string };
  try { body = await req.json(); } catch { return json({ error: "bad request" }, 400); }
  const id = typeof body.id === "string" ? body.id.toLowerCase() : "";
  if (!validPhoneId(id)) return json({ error: "bad phone id" }, 400);
  const action = body.action ?? "status";
  try {
    if (action === "allow") { await blobStore.set(id, Date.now() + ALLOW_MS); forgetMemo(id); }
    else if (action === "block") { await blobStore.set(id, 0); forgetMemo(id); }
    else if (action !== "status") return json({ error: "bad action" }, 400);
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : "storage error" }, 503);
  }
  const until = action === "allow" ? Date.now() + ALLOW_MS : action === "block" ? 0 : await blobStore.get(id);
  const left = Math.max(0, Math.ceil((until - Date.now()) / 1000));
  return json({ allowed: left > 0, secondsLeft: left, allowSeconds: ALLOW_MS / 1000 });
}
export const GET = () => new Response("POST only\n", { status: 405 });
