import { json } from "./_lib/http.js";
import { cleanup } from "./_lib/store.js";
export async function GET(req: Request) {
  if (req.headers.get("authorization") !== "Bearer " + process.env.CRON_SECRET) return json({ error: "forbidden" }, 403);
  return json({ removed: await cleanup() });
}
