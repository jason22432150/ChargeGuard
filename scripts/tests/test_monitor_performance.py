import importlib.util
import json
from pathlib import Path
import unittest

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("performance", root / "measure-monitor-performance.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
fixture_spec = importlib.util.spec_from_file_location("trace_fixtures", Path(__file__).with_name("test_monitor_acceptance.py"))
f = importlib.util.module_from_spec(fixture_spec)
fixture_spec.loader.exec_module(f)
SHA = "a" * 40


class MonitorPerformanceTests(unittest.TestCase):
    def summary(self, **kwargs):
        params = dict(trace=f.encode(f.row(), f.row(2, "reconciliation", now=5)),
                      expected=SHA, duration=5, interval=1, elapsed=5.5,
                      user_cpu=0.02, system_cpu=0.035, peak_bytes=10485760,
                      samples=[(0.1, 1000), (2.1, 1200)], completion="durationReached")
        params.update(kwargs)
        return m.summarize(**params)

    def test_cpu_memory_and_observation_math(self):
        r = self.summary()
        self.assertEqual(r["meanCPUPercentOfOneCore"], 1)
        self.assertEqual(r["sampledRSSChangeKiB"], 200)
        self.assertEqual(r["peakResidentBytes"], 10485760)
        self.assertEqual(r["acquisitionWindowsObserved"], 2)
        self.assertAlmostEqual(r["acquisitionWindowsPerMinute"], 120 / 5.5, places=5)
        self.assertEqual(r["qualification"], "pendingOperatorReview")
        for key in ("guiMeasured", "energyMeasured", "physicalMachineVerified", "executionAuthorized"):
            self.assertFalse(r[key])

    def test_sleep_does_not_count_as_acquisition(self):
        r = self.summary(trace=f.encode(f.row(), f.row(2, "sleep", 1, 1)))
        self.assertEqual(r["acquisitionWindowsObserved"], 1)
        self.assertEqual(r["monitorEvents"]["sleep"], 1)

    def test_no_or_one_rss_sample_not_growth_claim(self):
        for samples in ([], [(0, 123)]):
            r = self.summary(samples=samples)
            self.assertIsNone(r["sampledRSSChangeKiB"])
        self.assertIsNone(self.summary(samples=[])["maxSampledRSSKiB"])

    def test_option_bounds_and_event_budget(self):
        for duration, interval in ((4, 1), (3601, 60), (120, 1), (5, 0), (5, 61), (True, 1)):
            with self.assertRaises(m.Error):
                m.validate_options(duration, interval)
        m.validate_options(3600, 60)
        m.validate_options(900, 30)

    def test_invalid_measurements_rejected(self):
        for options in (dict(elapsed=0), dict(elapsed=4), dict(user_cpu=float("nan")),
                        dict(system_cpu=-1), dict(peak_bytes=0), dict(peak_bytes=True),
                        dict(samples=[(2, 1), (1, 2)]), dict(samples=[(6, 1)]),
                        dict(samples=[(0, -1)]), dict(completion="forcedKill")):
            with self.assertRaises(m.Error):
                self.summary(**options)

    def test_early_exit_requires_full_event_budget(self):
        with self.assertRaises(m.Error):
            self.summary(completion="eventLimitReached")
        rows = [f.row()] + [f.row(i, "reconciliation", now=i) for i in range(2, 121)]
        r = self.summary(trace=f.encode(*rows), completion="eventLimitReached", elapsed=120)
        self.assertEqual(r["acquisitionWindowsObserved"], 120)
        self.assertEqual(r["completionReason"], "eventLimitReached")

    def test_invalid_trace_cannot_become_performance_evidence(self):
        row = f.row()
        row["executionAuthorized"] = True
        with self.assertRaisesRegex(m.Error, "Monitor trace rejected: Unexpected authority flag"):
            self.summary(trace=f.encode(row))

    def test_malformed_trace_normalizes_dependency_exception(self):
        with self.assertRaisesRegex(m.Error, "Monitor trace rejected: Duplicate JSON field") as caught:
            self.summary(trace=b'{"a":1,"a":2}\n')
        self.assertIs(type(caught.exception), m.Error)
        self.assertIsInstance(caught.exception.__cause__, m.monitor.Error)
        self.assertIsNot(m.Error, m.monitor.Error)

    def test_summary_omits_raw_telemetry_and_pid(self):
        r = self.summary()
        self.assertNotIn("sessionID", json.dumps(r))
        self.assertNotIn("chargePercent", json.dumps(r))
        self.assertNotIn("pid", r)
        self.assertEqual(len(r["traceSHA256"]), 64)


if __name__ == "__main__":
    unittest.main()
