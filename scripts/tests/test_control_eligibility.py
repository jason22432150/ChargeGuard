import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("review", Path(__file__).resolve().parents[1] / "review-control-eligibility.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
SHA = "a" * 40


def fixture():
    report = dict.fromkeys(m.FLAGS, False)
    report.update(schemaVersion=1, revision=m.e.REVISION, sourceCommit=SHA,
                  collectedAtUTC="2026-12-05T00:00:00+00:00",
                  swiftVersion="Apple Swift version 6.0",
                  freshScratchBuildCompleted=True, sourceChecksPassed=True,
                  qualification="pendingOperatorReview",
                  inventory={
                      "host": {"model": "Mac14,5", "osVersion": "27.2.1", "osBuild": "26B131",
                               "hardwareArchitecture": "arm64", "processArchitecture": "arm64",
                               "translated": False},
                      "identityConsistent": True, "researchProfile": "appleSiliconNativeResearch",
                      "observation": "batteryObserved",
                      "battery": {"source": "ioPowerSources", "presence": "present",
                                  "chargePercent": 80, "powerSource": "adapter", "isCharging": False},
                      "physicalControlBlockers": sorted(m.GATES)})
    return report


def validate(report, sha=SHA):
    return m.validate(json.dumps(report).encode(), sha)


class ControlEligibilityTests(unittest.TestCase):
    def test_all_research_profiles_remain_blocked(self):
        for profile in m.PROFILE_ARCH:
            f = fixture()
            i = f["inventory"]
            i["researchProfile"] = profile
            if profile == "appleSiliconLegacyResearch":
                i["host"]["osVersion"] = "26.3.0"
            if profile.startswith("intel"):
                i["host"].update(model="MacBookPro16,1" if profile == "intelT2Research" else "MacBookPro14,1",
                                 hardwareArchitecture="x86_64", processArchitecture="x86_64", osVersion="15.7.0")
            r = validate(f)
            self.assertEqual(r["reviewDisposition"], "researchOnly")
            self.assertEqual(r["gateCounts"], {"satisfied": 0, "required": 9})
            self.assertEqual({c["capability"] for c in r["capabilities"]}, m.e.CAPABILITIES - {"readBattery"})
            self.assertTrue(all(c["status"] == "blocked" and not c["executionAuthorized"] for c in r["capabilities"]))
            self.assertFalse(r["executionAuthorized"])

    def test_desktop_and_virtual_fallback(self):
        for model in ("MacPro6,1", "iMac19,1", "VirtualMac2,1"):
            f = fixture()
            i = f["inventory"]
            i["host"]["model"] = model
            i["researchProfile"] = "readOnlyFallback"
            i["observation"] = "noInternalBattery"
            i["battery"].update(presence="absent", chargePercent=None, powerSource="unknown", isCharging=None)
            self.assertEqual(validate(f)["reviewDisposition"], "readOnlyFallback")

    def test_changed_identity_discards_candidate(self):
        f = fixture()
        i = f["inventory"]
        i.update(identityConsistent=False, researchProfile="readOnlyFallback", observation="identityChanged")
        i["battery"].update(presence="unknown", chargePercent=None, powerSource="unknown", isCharging=None)
        self.assertEqual(validate(f)["reportedObservation"], "identityChanged")
        i["researchProfile"] = "appleSiliconNativeResearch"
        with self.assertRaises(m.Error):
            validate(f)

    def test_authority_and_gate_changes_rejected(self):
        for key in m.FLAGS:
            f = fixture()
            f[key] = True
            with self.assertRaises(m.Error):
                validate(f)
        f = fixture()
        f["inventory"]["physicalControlBlockers"].pop()
        with self.assertRaises(m.Error):
            validate(f)

    def test_candidate_inconsistency_rejected(self):
        for key, value in (("hardwareArchitecture", "x86_64"), ("osVersion", "26.3.0"),
                           ("osBuild", None), ("model", "VirtualMac2,1")):
            f = fixture()
            f["inventory"]["host"][key] = value
            with self.assertRaises(m.Error):
                validate(f)

    def test_missing_or_mock_battery_cannot_qualify(self):
        for key, value in (("source", "mock"), ("chargePercent", None),
                           ("isCharging", None), ("chargePercent", True)):
            f = fixture()
            f["inventory"]["battery"][key] = value
            with self.assertRaises(m.Error):
                validate(f)

    def test_identity_schema_and_duplicate_json_rejected(self):
        with self.assertRaises(m.Error):
            validate(fixture(), "b" * 40)
        f = fixture()
        f["approval"] = True
        with self.assertRaises(m.Error):
            validate(f)
        with self.assertRaises(m.Error):
            m.validate(b'{"schemaVersion":1,"schemaVersion":1}', SHA)

    def test_summary_does_not_claim_authentication_or_release(self):
        r = validate(fixture())
        self.assertEqual(len(r["inputSHA256"]), 64)
        for key in ("sourceAuthenticityVerified", "physicalMachineVerified",
                    "releaseAuthorized", "nativeControlImplemented", "executionAuthorized"):
            self.assertFalse(r[key])
        self.assertTrue(all(g["satisfied"] is False for g in r["gates"]))
        self.assertNotIn("chargePercent", json.dumps(r))


if __name__ == "__main__":
    unittest.main()
