import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("monitor", Path(__file__).resolve().parents[1] / "monitor-acceptance.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
SHA = "a" * 40


def row(seq=1, reason="startup", gen=0, now=0, power="adapter", thermal=True):
    sleeping = reason == "sleep"
    battery = {"reason": reason, "freshness": "stale" if sleeping else "fresh",
               "stamp": {"sessionID": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                         "sequence": seq, "generation": gen, "emittedAt": now}}
    t = {"schemaVersion": 1, "mode": "registryDiagnostic", "generation": gen,
         "executionAuthorized": False, "physicalPolicyAvailable": False,
         "state": "sleeping" if sleeping else "unavailable"}
    if not sleeping:
        battery["stamp"]["acquiredAt"] = now
        battery["snapshot"] = {"source": "ioPowerSources", "presence": "present", "powerSource": power,
                               "chargePercent": 80, "isCharging": False}
        if thermal:
            t.update(state="fresh", windowStartedAt=now,
                     evidence={"source": "registryCandidate", "status": "diagnosticOnly",
                               "candidateCelsius": 36, "physicallyVerified": False,
                               "usableForPhysicalPolicy": False, "executionAuthorized": False})
    return {"schemaVersion": 1, "battery": battery, "thermal": t,
            "executionAuthorized": False, "physicalPolicyAvailable": False}


def encode(*rows):
    return ("\n".join(json.dumps(r) for r in rows) + "\n").encode()


class MonitorAcceptanceTests(unittest.TestCase):
    def test_complete_cycle_and_power_change(self):
        result = m.validate(encode(row(), row(2, "powerEvent", now=12, power="battery"),
                                    row(3, "sleep", 1, 20), row(4, "wake", 2, 90)), SHA)
        self.assertEqual(result["pairedSleepWake"], 1)
        self.assertEqual(result["observedPowerTransitions"], 1)
        self.assertEqual(result["qualification"], "pendingOperatorReview")
        self.assertFalse(result["physicalMachineVerified"])

    def test_incomplete_cycle_and_unpaired_wake(self):
        r = m.validate(encode(row(), row(2, "sleep", 1, 1)), SHA)
        self.assertTrue(r["endedSleeping"])
        self.assertEqual(r["pairedSleepWake"], 0)
        r = m.validate(encode(row(), row(2, "wake", 1, 1)), SHA)
        self.assertEqual(r["wakeWithoutObservedSleep"], 1)

    def test_sequence_session_generation_and_clock(self):
        for field, value in [("sequence", 3), ("sessionID", "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"),
                             ("generation", 1), ("emittedAt", -1), ("acquiredAt", 20)]:
            b = row(2, "reconciliation", now=10)
            b["battery"]["stamp"][field] = value
            with self.assertRaises(m.Error):
                m.validate(encode(row(), b), SHA)

    def test_sleep_cannot_retain_snapshot_or_receive_normal_event(self):
        b = row(2, "sleep", 1, 1)
        b["battery"]["snapshot"] = row()["battery"]["snapshot"]
        with self.assertRaises(m.Error):
            m.validate(encode(row(), b), SHA)
        with self.assertRaises(m.Error):
            m.validate(encode(row(), row(2, "sleep", 1, 1), row(3, "reconciliation", 1, 2)), SHA)

    def test_wake_rejects_pre_epoch_thermal_and_expired_window(self):
        b = row(3, "wake", 2, 50)
        b["thermal"]["windowStartedAt"] = 0
        with self.assertRaises(m.Error):
            m.validate(encode(row(), row(2, "sleep", 1, 1), b), SHA)
        b = row(2, "reconciliation", now=60)
        b["thermal"]["windowStartedAt"] = 0
        with self.assertRaises(m.Error):
            m.validate(encode(row(), b), SHA)

    def test_no_battery_and_missing_temperature(self):
        b = row(thermal=False)
        b["battery"]["snapshot"] = {"source": "ioPowerSources", "presence": "absent", "powerSource": "unknown"}
        r = m.validate(encode(b), SHA)
        self.assertEqual(r["batteryObservations"], 0)
        self.assertEqual(r["thermalDiagnosticObservations"], 0)

    def test_simulation_or_authority_rejected(self):
        for mutate in (lambda b: b["battery"]["snapshot"].update(source="mock"),
                       lambda b: b["thermal"].update(mode="simulation"),
                       lambda b: b.update(executionAuthorized=True),
                       lambda b: b["thermal"]["evidence"].update(physicallyVerified=True)):
            b = row()
            mutate(b)
            with self.assertRaises(m.Error):
                m.validate(encode(b), SHA)

    def test_truncated_duplicate_oversized_and_invalid_commit(self):
        for raw in (b"", encode(row())[:-1], b'{"a":1,"a":2}\n', b"x" * (m.MAX_BYTES + 1)):
            with self.assertRaises(m.Error):
                m.validate(raw, SHA)
        with self.assertRaises(m.Error):
            m.validate(encode(row()), "main")

    def test_retained_thermal_within_same_epoch(self):
        b = row(2, "reconciliation", now=5)
        b["thermal"]["windowStartedAt"] = 0
        self.assertEqual(m.validate(encode(row(), b), SHA)["thermalDiagnosticObservations"], 2)


if __name__ == "__main__":
    unittest.main()
