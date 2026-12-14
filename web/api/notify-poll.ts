// Scheduled poller (GitHub Actions). Authorised by CRON_SECRET. Watches each Cloud app and pushes via ntfy.
import { json } from "./_lib/http.js";
import { loadCfg, saveCfg, pollInstagram, pushNtfy } from "./_lib/notify.js";

export async function GET(req: Request) { return run(req); }
export async function POST(req: Request) { return run(req); }

async function run(req: Request) {
  if (req.headers.get("authorization") !== "Bearer " + process.env.CRON_SECRET) return json({ error: "forbidden" }, 403);
  const c = await loadCfg();
  let pushed = 0, checked = 0, changed = false;
  for (const a of Object.values(c.apps)) {
    if (a.method !== "cloud") continue;
    if (a.bundleId !== "com.burbn.instagram") continue;
    if (!a.sessionid && !a.bearer) continue; // waiting on a device-side capture
    checked++;
    const lastTs = c.seen[a.bundleId] ?? 0;
    const res = await pollInstagram(a, lastTs);
    if (!res.ok && res.expired) {
      if (!a.expiredNotified) {
        await pushNtfy(c.topic, { title: "Assign", body: "Instagram sign-in expired. Open Instagram (signed by Assign) to reconnect notifications.", tags: "warning", priority: "high" });
        a.expired = true; a.expiredNotified = true; changed = true;
      }
      continue;
    }
    if (res.ok) {
      if (a.expired) { a.expired = false; a.expiredNotified = false; changed = true; }
      if (lastTs === 0) {
        c.seen[a.bundleId] = res.maxTs; changed = true; // baseline: don't flood with history
      } else {
        for (const e of res.events) {
          const ok = await pushNtfy(c.topic, { title: "Instagram", body: e.sender + ": " + e.preview, click: "instagram://direct-inbox", tags: "speech_balloon" });
          if (ok) pushed++;
        }
        if (res.maxTs > lastTs) { c.seen[a.bundleId] = res.maxTs; changed = true; }
      }
    }
  }
  if (changed) await saveCfg(c);
  return json({ checked, pushed });
}
