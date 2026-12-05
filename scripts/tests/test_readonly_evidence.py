import copy
import importlib.util
import json
from pathlib import Path
import unittest

path = Path(__file__).resolve().parents[1] / "collect-readonly-evidence.py"
spec = importlib.util.spec_from_file_location("collector", path)
collector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(collector)


def fixture():
    return {
        "schemaVersion": 1, "revision": "CG-P04-010-v1",
        "nativeControlImplemented": False, "physicalMachineVerified": False,
        "executionAuthorized": False, "blockers": sorted(collector.BLOCKERS),
        "identityConsistent": True, "profile": "appleSiliconNativeResearch",
        "reason": "researchCandidate",
        "diagnostic": {
            "schemaVersion": 1,
            "host": {"platform": "macOS", "model": "Mac14,5",
                     "osVersion": "27.2.1", "osBuild": "26B131",
                     "hardwareArchitecture": "arm64", "processArchitecture": "arm64",
                     "translated": False, "serialNumber": "NOT_FOR_EXPORT"},
            "snapshot": {"source": "ioPowerSources", "presence": "present",
                         "powerSource": "adapter", "chargePercent": 80,
                         "isCharging": False, "details": {"private": "NOT_FOR_EXPORT"}},
            "capabilities": [{"capability": c, "controlAuthorized": False}
                             for c in sorted(collector.CAPABILITIES)],
        },
    }


class EvidenceTests(unittest.TestCase):
    def test_allowlisted_projection_and_no_raw_fields(self):
        summary = collector.summarize_inventory(fixture())
        self.assertEqual(summary["observation"], "batteryObserved")
        self.assertEqual(summary["battery"]["chargePercent"], 80)
        self.assertNotIn("NOT_FOR_EXPORT", json.dumps(summary))
        self.assertEqual(len(summary["physicalControlBlockers"]), 9)

    def test_no_battery_and_unknown_are_not_qualification(self):
        for presence, expected in [("absent", "noInternalBattery"), ("unknown", "incomplete")]:
            f = fixture()
            f.update(profile="readOnlyFallback", reason="fallback")
            f["diagnostic"]["snapshot"] = dict(source="ioPowerSources", presence=presence,
                                              powerSource="unknown")
            self.assertEqual(collector.summarize_inventory(f)["observation"], expected)

    def test_identity_changed_clears_telemetry(self):
        f = fixture()
        f.update(identityConsistent=False, profile="readOnlyFallback", reason="identityChanged")
        s = collector.summarize_inventory(f)
        self.assertEqual(s["observation"], "identityChanged")
        self.assertIsNone(s["battery"]["chargePercent"])
        self.assertEqual(s["battery"]["presence"], "unknown")

    def test_all_authority_flags_must_be_exactly_false(self):
        for key in ("nativeControlImplemented", "physicalMachineVerified", "executionAuthorized"):
            for value in (True, 0, None):
                f = fixture()
                f[key] = value
                with self.assertRaises(collector.EvidenceError):
                    collector.summarize_inventory(f)
        f = fixture()
        f["diagnostic"]["capabilities"][0]["controlAuthorized"] = True
        with self.assertRaises(collector.EvidenceError):
            collector.summarize_inventory(f)

    def test_mock_invalid_soc_and_missing_blockers_rejected(self):
        for field, value in [("source", "mock"), ("chargePercent", True),
                             ("chargePercent", float("nan")), ("chargePercent", 101)]:
            f = fixture()
            f["diagnostic"]["snapshot"][field] = value
            with self.assertRaises(collector.EvidenceError):
                collector.summarize_inventory(f)
        f = fixture()
        f["blockers"].pop()
        with self.assertRaises(collector.EvidenceError):
            collector.summarize_inventory(f)

    def test_contradictory_charging_and_power_are_not_reported(self):
        f = fixture()
        f["diagnostic"]["snapshot"].update(powerSource="battery", isCharging=True)
        b = collector.summarize_inventory(f)["battery"]
        self.assertEqual(b["powerSource"], "unknown")
        self.assertIsNone(b["isCharging"])

    def test_json_limits_duplicates_and_nonfinite(self):
        for raw in (b'{"a":1,"a":2}', b'{"a":NaN}', b'[]', b'\xff',
                    b'x' * (collector.MAX_REPORT_BYTES + 1)):
            with self.assertRaises(collector.EvidenceError):
                collector.parse_inventory(raw)
        self.assertEqual(collector.parse_inventory(b'{"a":1}'), {"a": 1})

    def test_missing_fields_and_invalid_host_rejected(self):
        f = fixture()
        del f["diagnostic"]["host"]["osVersion"]
        with self.assertRaises(collector.EvidenceError):
            collector.summarize_inventory(f)
        f = fixture()
        f["diagnostic"]["host"]["model"] = "personal/name"
        with self.assertRaises(collector.EvidenceError):
            collector.summarize_inventory(f)


if __name__ == "__main__":
    unittest.main()
