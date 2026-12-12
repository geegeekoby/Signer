#!/usr/bin/env python3
# Part of Assign (GPL-3.0-or-later). Packs a signed app folder (containing Payload/) into an IPA with proper Unix file modes.
# Why: zsign rewrites the files it signs as 0644 and writes its own zip without any Unix attributes. An IPA whose main executable isn't marked
# executable is refused by installd on the phone ("Unable to Install - Please try again later"). So we repack: Mach-O files 0755, folders 0755, others 0644.
# Usage: pack_ipa.py <folder-with-Payload> <out.ipa>
import os, stat, struct, sys, zipfile

MACHO = {0xFEEDFACF, 0xFEEDFACE, 0xCAFEBABE, 0xCAFEBABF, 0xBEBAFECA, 0xCFFAEDFE, 0xCEFAEDFE}

def is_macho(path):
    try:
        with open(path, "rb") as f: h = f.read(4)
    except OSError: return False
    return len(h) == 4 and struct.unpack(">I", h)[0] in MACHO

def mode_for(path, is_dir):
    if is_dir: return 0o755
    if is_macho(path) or os.stat(path).st_mode & 0o111: return 0o755
    return 0o644

def pack(root, out):
    if not os.path.isdir(os.path.join(root, "Payload")): raise SystemExit("no Payload folder in " + root)
    n = 0
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for dirpath, dirs, files in os.walk(os.path.join(root, "Payload")):
            dirs.sort(); files.sort()
            rel = os.path.relpath(dirpath, root).replace(os.sep, "/")
            zi = zipfile.ZipInfo(rel + "/", date_time=(2026, 1, 1, 0, 0, 0)); zi.external_attr = (stat.S_IFDIR | 0o755) << 16 | 0x10; zi.create_system = 3
            z.writestr(zi, b"")
            for f in files:
                p = os.path.join(dirpath, f); arc = os.path.relpath(p, root).replace(os.sep, "/")
                zi = zipfile.ZipInfo(arc, date_time=(2026, 1, 1, 0, 0, 0)); zi.create_system = 3
                if os.path.islink(p):
                    zi.external_attr = (stat.S_IFLNK | 0o777) << 16; z.writestr(zi, os.readlink(p))
                else:
                    zi.external_attr = (stat.S_IFREG | mode_for(p, False)) << 16; zi.compress_type = zipfile.ZIP_DEFLATED
                    with open(p, "rb") as src: z.writestr(zi, src.read(), compresslevel=6)
                n += 1
    return n

if __name__ == "__main__":
    if len(sys.argv) != 3: print(__doc__); sys.exit(2)
    print("packed %d files into %s" % (pack(sys.argv[1], sys.argv[2]), sys.argv[2]))
