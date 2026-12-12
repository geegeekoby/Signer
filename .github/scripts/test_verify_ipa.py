# Unit tests for verify_ipa.py's entitlement rules. Run: python3 .github/scripts/test_verify_ipa.py
import os, sys, unittest
sys.path.insert(0, os.path.dirname(__file__))
from verify_ipa import value_allowed, check_entitlements

FREE = {"application-identifier": "ABCDE12345.com.x.app.ABCDE12345", "com.apple.developer.team-identifier": "ABCDE12345",
        "get-task-allow": True, "keychain-access-groups": ["ABCDE12345.*"]}

class T(unittest.TestCase):
    def test_free_profile_entitlements_pass(self):
        self.assertEqual(check_entitlements(dict(FREE, **{"keychain-access-groups": ["ABCDE12345.com.x.app.ABCDE12345"]}), FREE), [])
    def test_private_entitlements_fail(self):
        p = check_entitlements({"platform-application": True, "com.apple.private.security.no-sandbox": True}, FREE)
        self.assertEqual(len(p), 2)
    def test_app_groups_fail_on_free(self):
        self.assertTrue(check_entitlements({"com.apple.security.application-groups": ["group.x"]}, FREE))
    def test_wildcards(self):
        self.assertTrue(value_allowed("application-identifier", "T.a.b", "T.*"))
        self.assertFalse(value_allowed("application-identifier", "U.a.b", "T.*"))
        self.assertTrue(value_allowed("keychain-access-groups", ["T.one", "T.two"], ["T.*"]))
    def test_bool(self):
        self.assertTrue(value_allowed("get-task-allow", False, True))
        self.assertFalse(value_allowed("get-task-allow", True, False))

if __name__ == "__main__": unittest.main()
