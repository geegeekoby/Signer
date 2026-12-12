// Part of Assign (GPL-3.0-or-later). Every page load gets its own random session id (sid). The registered device and the Apple ID
// session are stored under that id, so a reload starts with nothing and the user registers the device and signs in to Apple again.
import { cookie } from "./http.js";

export const SID_RE = /^[0-9a-f]{32}$/;
export const sidOf = (v: unknown): string | null => (typeof v === "string" && SID_RE.test(v) ? v : null);
/** The page-load id the browser sends with API calls (header X-Assign-Sid). */
export const reqSid = (req: Request): string | null => sidOf(req.headers.get("x-assign-sid"));
export const deviceKey = (sid: string) => "device-" + sid;
export const appleKey = (sid: string) => "apple-" + sid;
export const pendingKey = (sid: string) => "pending-" + sid;
export { cookie };
