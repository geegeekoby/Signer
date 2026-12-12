#!/usr/bin/env python3
# Part of Assign (GPL-3.0-or-later). Checks a signed IPA the way installd will, and prints a report with no secrets in it:
# profile (team, expiry, device list, app id), signing certificate in the profile, entitlements of every binary against the profile,
# and that every Mach-O is signed by the same team. Exit code 1 (with reasons) if the IPA would be refused.
# Usage: verify_ipa.py <signed.ipa> <signing-cert.pem> [udid]
import datetime, glob, os, plistlib, struct, subprocess, sys, tempfile, zipfile, hashlib, base64, re

def macho_slices(data):
    magic = struct.unpack(">I", data[:4])[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        n = struct.unpack(">I", data[4:8])[0]
        w = 20 if magic == 0xCAFEBABE else 32
        out = []
        for i in range(n):
            if magic == 0xCAFEBABE: cpu, sub, off, size, _ = struct.unpack(">IIIII", data[8 + w*i: 8 + w*i + 20])
            else: cpu, sub, off, size, _, _ = struct.unpack(">IIQQII", data[8 + w*i: 8 + w*i + 32])
            out.append(data[off:off + size])
        return out
    if struct.unpack("<I", data[:4])[0] in (0xFEEDFACF, 0xFEEDFACE): return [data]
    return []

def is_macho(path):
    try:
        with open(path, "rb") as f: h = f.read(4)
    except OSError: return False
    return len(h) == 4 and (struct.unpack(">I", h)[0] in (0xCAFEBABE, 0xCAFEBABF) or struct.unpack("<I", h)[0] in (0xFEEDFACF, 0xFEEDFACE))

def signature_info(sl):
    """Returns dict(signed, team, identifier, entitlements(dict|None)) for one Mach-O slice."""
    ncmds = struct.unpack("<I", sl[16:20])[0]
    off = 32 if struct.unpack("<I", sl[:4])[0] == 0xFEEDFACF else 28
    cs = None
    for _ in range(ncmds):
        cmd, size = struct.unpack("<II", sl[off:off + 8])
        if cmd == 0x1D: cs = struct.unpack("<II", sl[off + 8:off + 16])
        off += size
    info = {"signed": False, "team": None, "identifier": None, "entitlements": None}
    if not cs: return info
    blob = sl[cs[0]:cs[0] + cs[1]]
    if len(blob) < 12 or struct.unpack(">I", blob[:4])[0] != 0xFADE0CC0: return info
    count = struct.unpack(">I", blob[8:12])[0]
    for i in range(count):
        typ, bo = struct.unpack(">II", blob[12 + 8*i: 20 + 8*i])
        magic, length = struct.unpack(">II", blob[bo:bo + 8])
        if magic == 0xFADE0C02 and typ == 0:  # primary CodeDirectory
            cd = blob[bo:bo + length]
            version = struct.unpack(">I", cd[8:12])[0]
            ident_off = struct.unpack(">I", cd[20:24])[0]
            info["identifier"] = cd[ident_off:cd.index(b"\0", ident_off)].decode()
            if version >= 0x20200:
                team_off = struct.unpack(">I", cd[48:52])[0]
                if team_off: info["team"] = cd[team_off:cd.index(b"\0", team_off)].decode()
            info["signed"] = True
        elif magic == 0xFADE7171:
            info["entitlements"] = plistlib.loads(blob[bo + 8:bo + length])
    return info

def decode_profile(path):
    out = subprocess.run(["openssl", "cms", "-verify", "-noverify", "-inform", "DER", "-in", path], capture_output=True)
    if out.returncode != 0 or not out.stdout:
        out = subprocess.run(["openssl", "smime", "-verify", "-noverify", "-inform", "DER", "-in", path], capture_output=True)
    if not out.stdout: raise ValueError("embedded.mobileprovision could not be decoded")
    return plistlib.loads(out.stdout)

def value_allowed(key, have, allowed):
    """True if entitlement value 'have' is permitted by the profile value 'allowed' (Apple's wildcard rules: 'TEAM.*' and '*')."""
    def one(h, a):
        if isinstance(a, str) and isinstance(h, str):
            if a == h or a == "*": return True
            if a.endswith("*"): return h.startswith(a[:-1])
            return False
        return h == a
    if isinstance(have, list):
        al = allowed if isinstance(allowed, list) else [allowed]
        return all(any(one(h, a) for a in al) for h in have)
    if isinstance(allowed, list): return any(one(have, a) for a in allowed)
    if isinstance(have, bool) and isinstance(allowed, bool): return (not have) or allowed
    return one(have, allowed)

def check_entitlements(have, profile_ents):
    """Returns a list of problems: entitlements the binary claims that the profile doesn't grant."""
    problems = []
    for k, v in (have or {}).items():
        if k not in profile_ents: problems.append("entitlement not in profile: " + k)
        elif not value_allowed(k, v, profile_ents[k]): problems.append("entitlement value not allowed by profile: " + k)
    return problems

APPLE_ROOT_URLS = ["https://www.apple.com/appleca/AppleIncRootCertificate.cer", "https://www.apple.com/certificateauthority/AppleRootCA-G3.cer"]

def code_directory_and_cms(sl):
    """(primary CodeDirectory bytes, CMS signature DER or None) of one Mach-O slice."""
    ncmds = struct.unpack("<I", sl[16:20])[0]
    off = 32 if struct.unpack("<I", sl[:4])[0] == 0xFEEDFACF else 28
    cs = None
    for _ in range(ncmds):
        cmd, size = struct.unpack("<II", sl[off:off + 8])
        if cmd == 0x1D: cs = struct.unpack("<II", sl[off + 8:off + 16])
        off += size
    if not cs: return None, None
    blob = sl[cs[0]:cs[0] + cs[1]]
    cd = cms = None
    for i in range(struct.unpack(">I", blob[8:12])[0]):
        typ, bo = struct.unpack(">II", blob[12 + 8*i: 20 + 8*i])
        length = struct.unpack(">I", blob[bo + 4:bo + 8])[0]
        if typ == 0: cd = blob[bo:bo + length]
        elif typ == 0x10000: cms = blob[bo + 8:bo + length]
    return cd, cms

def fetch_apple_roots(tmp):
    """Apple's roots as one PEM file (best effort: None if offline). APPLE_ROOTS_PEM overrides (tests)."""
    if os.environ.get("APPLE_ROOTS_PEM"): return os.environ["APPLE_ROOTS_PEM"]
    import urllib.request
    pem = b""
    for u in APPLE_ROOT_URLS:
        try:
            der = urllib.request.urlopen(u, timeout=15).read()
            pem += subprocess.run(["openssl", "x509", "-inform", "DER"], input=der, capture_output=True).stdout
        except Exception: pass
    if not pem: return None
    p = os.path.join(tmp, "apple-roots.pem"); open(p, "wb").write(pem); return p

def check_cert_and_signature(cert_pem, team, main_slice, tmp, now=None):
    """What installd's code-signature validation looks at beyond the profile: the leaf certificate (team, dates, code-signing use), the CMS
    signature over the CodeDirectory, and the chain to Apple's root. Returns (report lines, error list)."""
    rep, errs = [], []
    txt = subprocess.run(["openssl", "x509", "-in", cert_pem, "-noout", "-text", "-subject", "-dates", "-nameopt", "RFC2253"], capture_output=True, text=True).stdout
    sub = re.search(r"^subject=(.*)$", txt, re.M); sub = sub.group(1) if sub else ""
    ou = re.search(r"OU=([A-Z0-9]{10})", sub)
    if ou and team and ou.group(1) != team: errs.append("signing certificate belongs to team %s but the profile is for %s" % (ou.group(1), team))
    nb = re.search(r"notBefore=(.*)", txt); na = re.search(r"notAfter=(.*)", txt)
    now = now or datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    try:
        b = datetime.datetime.strptime(nb.group(1).strip(), "%b %d %H:%M:%S %Y GMT"); a = datetime.datetime.strptime(na.group(1).strip(), "%b %d %H:%M:%S %Y GMT")
        rep.append("signing certificate valid %s .. %s UTC" % (b, a))
        if now < b: errs.append("signing certificate isn't valid yet (starts %s UTC)" % b)
        if now > a: errs.append("signing certificate has expired (%s UTC)" % a)
    except Exception: pass
    if "Code Signing" not in txt: errs.append("signing certificate isn't allowed to sign code (no Code Signing extended key usage)")
    cd, cms = code_directory_and_cms(main_slice)
    if cd is None or not cms: return rep + ["CMS signature: none found"], errs + ["the main binary has no CMS signature (only ad-hoc signed)"]
    open(os.path.join(tmp, "cd.bin"), "wb").write(cd); open(os.path.join(tmp, "sig.der"), "wb").write(cms)
    v = subprocess.run(["openssl", "cms", "-verify", "-noverify", "-binary", "-inform", "DER", "-in", os.path.join(tmp, "sig.der"), "-content", os.path.join(tmp, "cd.bin"), "-out", os.devnull], capture_output=True, text=True)
    if v.returncode == 0: rep.append("CMS signature over the CodeDirectory: valid")
    else: errs.append("the CMS signature doesn't match the CodeDirectory: " + v.stderr.strip()[:200])
    chain = subprocess.run(["openssl", "pkcs7", "-inform", "DER", "-in", os.path.join(tmp, "sig.der"), "-print_certs"], capture_output=True, text=True).stdout
    chain_path = os.path.join(tmp, "chain.pem"); open(chain_path, "w").write(chain)
    names = re.findall(r"^subject=(.*)$", chain, re.M)
    rep.append("certificates embedded in the signature: %d (%s)" % (len(names), "; ".join(re.sub(r".*CN=([^,]*).*", r"\1", n) for n in names)[:200]))
    roots = fetch_apple_roots(tmp)
    if roots is None: rep.append("chain to Apple root: not checked (couldn't download Apple's roots)")
    else:
        c = subprocess.run(["openssl", "verify", "-CAfile", roots, "-untrusted", chain_path, "-attime", str(int(now.replace(tzinfo=datetime.timezone.utc).timestamp())), cert_pem], capture_output=True, text=True)
        if c.returncode == 0 and ": OK" in c.stdout: rep.append("chain to Apple root: OK")
        else: rep.append("chain to Apple root: NOT VERIFIED (" + (c.stdout + c.stderr).strip().replace("\n", " ")[:200] + ")")  # informational: the phone has its own trust store
    return rep, errs

def main(ipa, cert_pem, udid=None):
    errors, report = [], []
    tmp = tempfile.mkdtemp()
    with zipfile.ZipFile(ipa) as z:
        z.extractall(tmp)
        zmodes = {i.filename: (i.external_attr >> 16) & 0o7777 for i in z.infolist()}
    apps = glob.glob(os.path.join(tmp, "Payload", "*.app"))
    if len(apps) != 1: print("FAIL: expected one Payload/*.app"); return 1
    app = apps[0]
    info = plistlib.load(open(os.path.join(app, "Info.plist"), "rb"))
    bid = info.get("CFBundleIdentifier")
    report.append("bundle id: %s  version: %s (%s)  min iOS: %s" % (bid, info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"), info.get("MinimumOSVersion")))
    prof_path = os.path.join(app, "embedded.mobileprovision")
    if not os.path.exists(prof_path): print("FAIL: no embedded.mobileprovision"); return 1
    prof = decode_profile(prof_path)
    team = (prof.get("TeamIdentifier") or [None])[0]
    pents = prof.get("Entitlements", {})
    exp = prof.get("ExpirationDate")
    devices = [d.lower() for d in prof.get("ProvisionedDevices", [])]
    report.append("profile: %r team %s, expires %s, %d device(s), get-task-allow=%s, all-devices=%s" % (prof.get("Name"), team, exp, len(devices), pents.get("get-task-allow"), prof.get("ProvisionsAllDevices", False)))
    report.append("profile entitlements: " + ", ".join(sorted(pents.keys())))
    if exp and exp.replace(tzinfo=None) < datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None): errors.append("profile has expired")
    appid = pents.get("application-identifier", "")
    if not value_allowed("application-identifier", "%s.%s" % (team, bid), appid): errors.append("profile application-identifier %s doesn't cover %s.%s" % (appid, team, bid))
    if udid:
        if prof.get("ProvisionsAllDevices"): report.append("device: profile covers all devices")
        elif udid.lower() in devices: report.append("device: the registered iPhone is in the profile")
        else: errors.append("the registered iPhone (UDID ending %s) is NOT in the profile's ProvisionedDevices" % udid[-6:])
    # signing certificate must be one of the profile's DeveloperCertificates
    der = subprocess.run(["openssl", "x509", "-in", cert_pem, "-outform", "DER"], capture_output=True).stdout
    if der:
        in_prof = any(bytes(c) == der for c in prof.get("DeveloperCertificates", []))
        report.append("signing certificate in profile: %s" % ("yes" if in_prof else "NO"))
        if not in_prof: errors.append("the signing certificate isn't one of the profile's DeveloperCertificates")
    main_exe = os.path.realpath(os.path.join(app, info.get("CFBundleExecutable", "")))
    nested_bundles = []
    for root, dirs, files in os.walk(app):
        for d in dirs:
            if d.endswith(".appex") or d.endswith(".app") or d.endswith(".xpc"): nested_bundles.append(os.path.relpath(os.path.join(root, d), app))
        for f in files:
            p = os.path.join(root, f)
            if os.path.islink(p) or not is_macho(p): continue
            rel = os.path.relpath(p, app)
            zname = os.path.relpath(p, tmp).replace(os.sep, "/")
            if not zmodes.get(zname, 0) & 0o111: errors.append("not marked executable in the IPA's zip (installd refuses an app whose executable has no x permission): " + rel)
            for sl in macho_slices(open(p, "rb").read()):
                si = signature_info(sl)
                if not si["signed"]: errors.append("unsigned binary: " + rel); continue
                if si["team"] != team: errors.append("binary signed by another team (%s): %s" % (si["team"], rel))
                if os.path.realpath(p) == main_exe:
                    r2, e2 = check_cert_and_signature(cert_pem, team, sl, tmp); report += r2; errors += e2
                    report.append("main binary entitlements: " + ", ".join(sorted((si["entitlements"] or {}).keys())))
                    errors += check_entitlements(si["entitlements"], pents)
                elif si["entitlements"]:
                    errors += ["%s (%s)" % (e, rel) for e in check_entitlements(si["entitlements"], pents)]
    if nested_bundles: errors.append("nested app bundles/extensions need their own App IDs and profiles on a free account: " + ", ".join(nested_bundles))
    print("\n".join(report))
    if errors:
        print("FAIL:\n  - " + "\n  - ".join(errors)); return 1
    print("OK: installd should accept this IPA on the registered device"); return 0

if __name__ == "__main__":
    if len(sys.argv) < 3: print(__doc__); sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else None))

