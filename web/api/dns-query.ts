// Assign Shield DoH endpoint (RFC 8484). /dns-query blocks revoke checks; /dns-query/updates also hides iOS updates.
// Edge runtime: tiny, quick to start, Web APIs only. The logic lives in _lib/doh.ts so it can be tested.
import { handleDns } from "./_lib/doh.js";

export const config = { runtime: "edge" };
export const GET = (req: Request) => handleDns(req);
export const POST = (req: Request) => handleDns(req);
