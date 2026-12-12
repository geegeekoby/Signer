// Serves the Assign Shield profiles (public, no passcode): /shield.mobileconfig and /shield-updates.mobileconfig.
import { VARIANTS, buildProfile } from "./_lib/shield.js";
import { origin } from "./_lib/http.js";

export async function GET(req: Request) {
  const u = new URL(req.url);
  const v = u.searchParams.get("v") === "updates" || /updates/.test(u.pathname) ? VARIANTS.updates : VARIANTS.revoke;
  // SHIELD_BASE_URL lets the profile point at a separate deployment of the endpoint (for example a dedicated project).
  const base = process.env.SHIELD_BASE_URL || origin(req);
  return new Response(buildProfile(v, base), { status: 200, headers: {
    "content-type": "application/x-apple-aspen-config; charset=utf-8",
    "content-disposition": 'attachment; filename="' + v.file + '"',
    "cache-control": "no-cache" } });
}
