// Part of Assign (GPL-3.0-or-later). Tolerant plist parsing for Apple's GrandSlam payloads.
import * as plist from "plist";

/** Parses XML plist text. Apple's decrypted "spd" and app-token payloads are a bare <dict>...</dict> with no <plist> wrapper
 *  (Rust's plist crate and Python's plistlib accept that, the npm plist package throws "First element should be <plist>"), so wrap it first. */
export function parseLoosePlist(input: string | Uint8Array, what = "Apple's reply"): any {
  const text = (typeof input === "string" ? input : Buffer.from(input).toString("utf8")).replace(/^\uFEFF/, "").trim();
  if (!text) throw new Error(what + " was empty");
  if (!text.startsWith("<")) throw new Error(what + " wasn't a plist (it started with " + JSON.stringify(text.slice(0, 1)) + ", " + text.length + " bytes)");
  let xml = text;
  if (!/<plist[\s>]/.test(xml)) {
    const body = xml.replace(/^<\?xml[^>]*\?>\s*/, "").replace(/^<!DOCTYPE[^>]*>\s*/i, "");
    xml = '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0">' + body + "</plist>";
  }
  try { return plist.parse(xml); }
  catch (e) { throw new Error(what + " couldn't be read as a plist: " + (e as Error).message); }
}
