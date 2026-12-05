import importlib.util
from pathlib import Path
import plistlib
import unittest

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("audit", root / "audit-dev-package.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
ADHOC = b"CodeDirectory v=20400 size=123 flags=0x20002(adhoc,linker-signed) hashes=2+0 location=embedded\n"


class SecurityAuditTests(unittest.TestCase):
    def test_adhoc_is_not_distribution_identity(self):
        result = a.parse_signature(0, ADHOC, b"", True)
        self.assertEqual(result["signatureObservation"], "adHoc")
        self.assertTrue(result["executableSignatureVerified"])
        self.assertFalse(result["hardenedRuntimeObserved"])
        self.assertEqual(result["entitlementCount"], 0)

    def test_unsigned_only_on_explicit_diagnostic(self):
        r = a.parse_signature(1, b"code object is not signed at all", b"", False)
        self.assertEqual(r["signatureObservation"], "unsigned")
        self.assertIsNone(r["entitlementCount"])
        self.assertFalse(r["entitlementsInspected"])
        with self.assertRaises(a.Error):
            a.parse_signature(1, b"permission denied", b"", False)

    def test_invalid_or_unexpected_signature_rejected(self):
        for metadata, verified in [(b"", True), (ADHOC, False),
                                    (ADHOC + ADHOC, True),
                                    (b"CodeDirectory v=20400 flags=0x10000(runtime)\n", True)]:
            with self.assertRaises(a.Error):
                a.parse_signature(0, metadata, b"", verified)

    def test_every_entitlement_is_rejected(self):
        for value in (True, False):
            for key in ("com.apple.security.get-task-allow",
                        "com.apple.security.cs.disable-library-validation",
                        "unexpected"):
                with self.assertRaises(a.Error):
                    a.parse_signature(0, ADHOC, plistlib.dumps({key: value}), True)
        self.assertEqual(a.parse_signature(0, ADHOC, plistlib.dumps({}), True)["entitlementCount"], 0)

    def test_linkage_classification(self):
        raw = b"ChargeGuard:\n"
        for lib in ("/usr/lib/libSystem.B.dylib", "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
                    "/System/Library/PrivateFrameworks/Example.framework/Example",
                    "@rpath/libswift_Concurrency.dylib", "/tmp/example.dylib"):
            raw += ("    " + lib + " (compatibility version 1.0.0, current version 1.0.0)\n").encode()
        self.assertEqual(a.summarize_libraries(raw), dict(system=2, privateFramework=1, runtimeRelative=1, other=1))

    def test_invalid_linkage_rejected(self):
        for raw in (b"", b"binary:\nunknown\n", b"binary:\n"):
            with self.assertRaises(a.Error):
                a.summarize_libraries(raw)

    def test_plist_allowlist_and_expected_metadata(self):
        info = plistlib.loads((root.parent / "AppBundle/Info.plist").read_bytes())
        a.validate_metadata(info)
        info["SMPrivilegedExecutables"] = {}
        with self.assertRaises(a.Error):
            a.validate_metadata(info)

    def test_blockers_remain_explicit(self):
        self.assertEqual(len(set(a.BLOCKERS)), 10)
        self.assertIn("explicitReleaseApprovalRequired", a.BLOCKERS)


if __name__ == "__main__":
    unittest.main()
