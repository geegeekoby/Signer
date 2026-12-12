// Part of Assign (GPL-3.0-or-later). Small helpers so network failures say which host and step failed, in plain words.

/** Turns a fetch/undici/websocket failure into a short phrase such as "timed out" or "connection refused". */
export function netReason(e: unknown): string {
  const err = e as any;
  const cause = err?.cause;
  const code: string | undefined = cause?.code || err?.code;
  const name: string | undefined = err?.name;
  if (name === "TimeoutError" || name === "AbortError" || code === "UND_ERR_CONNECT_TIMEOUT" || code === "UND_ERR_HEADERS_TIMEOUT" || code === "UND_ERR_BODY_TIMEOUT" || code === "ETIMEDOUT" || /timed out|timeout/i.test(String(err?.message))) return "timed out";
  switch (code) {
    case "ECONNREFUSED": return "connection refused";
    case "ECONNRESET": case "UND_ERR_SOCKET": return "connection dropped";
    case "ENOTFOUND": case "EAI_AGAIN": return "DNS lookup failed";
    case "EBUSY": case "EHOSTUNREACH": case "ENETUNREACH": return "host unreachable";
    case "DEPTH_ZERO_SELF_SIGNED_CERT": case "SELF_SIGNED_CERT_IN_CHAIN": case "UNABLE_TO_VERIFY_LEAF_SIGNATURE": case "CERT_HAS_EXPIRED": return "TLS certificate not trusted";
  }
  if (code) return String(code);
  return err?.message ? String(err.message) : String(e);
}

/** An error whose message already names the host and step, so it can be shown to the user as is. */
export class NetStepError extends Error {
  constructor(public host: string, public step: string, public reason: string) {
    super("Couldn't reach " + step + " (" + host + "): " + reason);
  }
}

export const hostOf = (url: string) => { try { return new URL(url).host; } catch { return url; } };

/** fetch with a hard timeout that throws NetStepError naming host and step. Non-2xx responses are returned, not thrown. */
export async function stepFetch(f: (url: string, init: any) => Promise<Response>, url: string, step: string, timeoutMs: number, init: Record<string, any> = {}): Promise<Response> {
  try { return await f(url, { ...init, signal: AbortSignal.timeout(timeoutMs) }); }
  catch (e) { throw new NetStepError(hostOf(url), step, netReason(e)); }
}
