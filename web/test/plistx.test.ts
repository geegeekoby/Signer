import test from "node:test";
import assert from "node:assert/strict";
import * as plist from "plist";
import { parseLoosePlist } from "../api/_lib/plistx.js";

// Shape of Apple's decrypted spd: XML declaration and DOCTYPE, then a bare <dict> (no <plist> element). Values are made up.
const BARE = '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<dict><key>adsid</key><string>000123-45</string><key>GsIdmsToken</key><string>tok</string><key>sk</key><data>c2s=</data><key>t</key><dict><key>com.apple.gs.idms.pet</key><dict><key>token</key><string>pet</string></dict></dict></dict>\n';

test("a bare <dict> spd parses (the npm plist package alone throws on it)", () => {
  assert.throws(() => plist.parse(BARE), /plist/i);
  const d = parseLoosePlist(Buffer.from(BARE), "spd");
  assert.equal(d.adsid, "000123-45");
  assert.equal(d.t["com.apple.gs.idms.pet"].token, "pet");
  assert.ok(d.sk instanceof Uint8Array);
});

test("a bare <dict> without any header parses", () => {
  assert.equal(parseLoosePlist("<dict><key>a</key><integer>1</integer></dict>").a, 1);
});

test("a normal <plist> document parses unchanged", () => {
  const x = plist.build({ Response: { Status: { ec: 0, au: "trustedDeviceSecondaryAuth" } } } as any);
  assert.equal(parseLoosePlist(x).Response.Status.au, "trustedDeviceSecondaryAuth");
});

test("empty, JSON and HTML replies give clear errors, not 'malformed document'", () => {
  assert.throws(() => parseLoosePlist("", "Apple's code check"), /Apple's code check was empty/);
  assert.throws(() => parseLoosePlist('{"a":1}', "x"), /x wasn't a plist/);
  assert.throws(() => parseLoosePlist("<html><body>Bad gateway</body></html>", "x"), /x couldn't be read as a plist|isn't|First element/);
});
