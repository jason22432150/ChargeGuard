import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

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

    def test_inspection_uses_identical_standalone_copy_and_cleans_up(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "ChargeGuard.app/Contents/MacOS/chargeguard-app"
            exe.parent.mkdir(parents=True)
            exe.write_bytes(b"fixture bytes")
            exe.chmod(0o755)
            digest = a.p.digest(exe)
            inspected = []

            def command(args):
                path = Path(args[-1])
                self.assertNotEqual(path, exe)
                self.assertNotIn("ChargeGuard.app", path.parts)
                self.assertEqual(a.p.digest(path), digest)
                inspected.append(path)
                if "--display" in args:
                    return subprocess.CompletedProcess(args, 0, b"", ADHOC)
                self.assertIn("--strict", args)
                self.assertIn("--verify", args)
                return subprocess.CompletedProcess(args, 0, b"", b"")

            with patch.object(a, "call", side_effect=command):
                report = a.inspect_signature(exe, digest)
            self.assertTrue(report["executableSignatureVerified"])
            self.assertEqual(len(inspected), 2)
            self.assertEqual(inspected[0], inspected[1])
            self.assertFalse(inspected[0].exists())
            self.assertEqual(a.p.digest(exe), digest)

    def test_strict_failure_is_not_downgraded_to_unsigned_or_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "chargeguard-app"
            exe.write_bytes(b"fixture bytes")
            exe.chmod(0o755)
            def command(args):
                if "--display" in args:
                    return subprocess.CompletedProcess(args, 0, b"", ADHOC)
                return subprocess.CompletedProcess(args, 1, b"",
                    (args[-1] + ": code or signature modified").encode())
            with patch.object(a, "call", side_effect=command):
                with self.assertRaisesRegex(a.Error, "code or signature modified") as caught:
                    a.inspect_signature(exe, a.p.digest(exe))
                self.assertNotIn("chargeguard-signature-audit-", str(caught.exception))

    def test_digest_mismatch_rejected_before_codesign(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "chargeguard-app"
            exe.write_bytes(b"fixture bytes")
            exe.chmod(0o755)
            with patch.object(a, "call") as command:
                with self.assertRaisesRegex(a.Error, "differs from manifest"):
                    a.inspect_signature(exe, "0" * 64)
                command.assert_not_called()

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
