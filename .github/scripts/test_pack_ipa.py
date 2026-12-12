# Tests for pack_ipa.py. Run: python3 .github/scripts/test_pack_ipa.py
import os, struct, sys, tempfile, unittest, zipfile
sys.path.insert(0, os.path.dirname(__file__))
from pack_ipa import pack

class T(unittest.TestCase):
    def test_modes_and_layout(self):
        d = tempfile.mkdtemp(); app = os.path.join(d, "Payload", "X.app"); os.makedirs(os.path.join(app, "Frameworks", "F.framework"))
        macho = struct.pack("<I", 0xFEEDFACF) + b"\0" * 60
        for p, data in [("X", macho), ("Frameworks/F.framework/F", macho), ("Info.plist", b"<plist/>"), ("data.bin", b"abc")]:
            with open(os.path.join(app, p), "wb") as f: f.write(data)
            os.chmod(os.path.join(app, p), 0o644)  # what zsign leaves behind
        os.symlink("F", os.path.join(app, "Frameworks", "F.framework", "Current"))
        out = os.path.join(d, "o.ipa"); pack(d, out)
        z = zipfile.ZipFile(out); m = {i.filename: (i.external_attr >> 16) for i in z.infolist()}
        self.assertEqual(z.namelist()[0], "Payload/")
        self.assertEqual(m["Payload/X.app/X"] & 0o777, 0o755)
        self.assertEqual(m["Payload/X.app/Frameworks/F.framework/F"] & 0o777, 0o755)
        self.assertEqual(m["Payload/X.app/Info.plist"] & 0o777, 0o644)
        self.assertEqual(m["Payload/X.app/"] & 0o777, 0o755)
        self.assertEqual(m["Payload/X.app/Frameworks/F.framework/Current"] >> 12, 0o12)  # symlink
        self.assertEqual(z.read("Payload/X.app/X"), macho)
        self.assertIsNone(z.testzip())
    def test_needs_payload(self):
        with self.assertRaises(SystemExit): pack(tempfile.mkdtemp(), "/tmp/x.ipa")

if __name__ == "__main__": unittest.main()
