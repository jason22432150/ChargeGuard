import copy
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest

path = Path(__file__).resolve().parents[1] / "package-dev-app.py"
spec = importlib.util.spec_from_file_location("packager", path)
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)
SHA = "a" * 40


class PackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.exe = self.root / p.EXEC
        self.exe.parent.mkdir(parents=True)
        self.exe.write_bytes(b"fixture-not-an-executable")
        self.exe.chmod(0o755)
        info = {"CFBundleIdentifier": "org.chargeguard.development",
                "CFBundleExecutable": "chargeguard-app", "CFBundlePackageType": "APPL",
                "LSMinimumSystemVersion": "13.0", "CFBundleShortVersionString": "0.1.0",
                "CFBundleVersion": "1", "LSUIElement": True}
        (self.root / p.PLIST).write_bytes(plistlib.dumps(info))
        (self.root / p.PLIST).chmod(0o644)
        self.manifest = self.root / "manifest.json"
        self.manifest.touch(mode=0o600)
        self.record = {"schemaVersion": 1, "revision": p.REVISION, "sourceCommit": SHA,
                       "sourceTree": "b" * 40, "architecture": "arm64",
                       "buildConfiguration": "release", "buildTargetMinimumMacOS": "13.0",
                       "developmentOnly": True, "sourceArchiveBuild": True,
                       "distributionSigned": False, "notarized": False,
                       "guiAcceptancePerformed": False, "physicalMachineVerified": False,
                       "headlessSelfCheck": dict.fromkeys(p.FLAGS, False),
                       "files": p.inventory(self.root)}
        self.save()

    def save(self):
        self.manifest.write_text(json.dumps(self.record))

    def test_valid_fixture_does_not_execute_binary(self):
        self.assertEqual(p.verify(self.root, SHA), self.record)

    def test_wrong_commit_rejected(self):
        with self.assertRaises(p.Error):
            p.verify(self.root, "b" * 40)

    def test_modified_file_rejected(self):
        self.exe.write_bytes(b"modified")
        with self.assertRaises(p.Error):
            p.verify(self.root, SHA)

    def test_extra_file_rejected(self):
        (self.exe.parent / "helper").write_bytes(b"x")
        with self.assertRaises(p.Error):
            p.verify(self.root, SHA)

    def test_symlink_rejected(self):
        original = self.root / "outside"
        original.write_bytes(self.exe.read_bytes())
        self.exe.unlink()
        self.exe.symlink_to(original)
        with self.assertRaises(p.Error):
            p.regular(self.exe, 0o755)

    def test_wrong_mode_rejected(self):
        self.exe.chmod(0o777)
        with self.assertRaises(p.Error):
            p.verify(self.root, SHA)

    def test_authority_and_qualification_flags_rejected(self):
        for key in ("physicalMachineVerified", "notarized", "distributionSigned", "guiAcceptancePerformed"):
            original = self.record[key]
            self.record[key] = True
            self.save()
            with self.assertRaises(p.Error):
                p.verify(self.root, SHA)
            self.record[key] = original
        self.record["headlessSelfCheck"]["executionAuthorized"] = True
        self.save()
        with self.assertRaises(p.Error):
            p.verify(self.root, SHA)

    def test_self_check_requires_exact_flags(self):
        report = dict.fromkeys(p.FLAGS, False)
        report.update(schemaVersion=1, bundleIdentifier="org.chargeguard.development",
                      agentBundle=True, monitoringImplemented=True, policySimulationOnly=True,
                      notificationSimulationOnly=True, magSafeSimulationOnly=True,
                      supportedInterfaceLanguages=["zh-Hant", "zh-Hans", "en"])
        self.assertEqual(p.validate_self_check(report), dict.fromkeys(p.FLAGS, False))
        report["executionAuthorized"] = 0
        with self.assertRaises(p.Error):
            p.validate_self_check(report)

    def test_duplicate_manifest_key_rejected(self):
        self.manifest.write_text('{"sourceCommit":"x","sourceCommit":"y"}')
        with self.assertRaises(p.Error):
            p.verify(self.root, SHA)


if __name__ == "__main__":
    unittest.main()
