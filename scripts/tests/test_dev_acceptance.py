import copy
import importlib.util
import json
import os
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("summary", Path(__file__).resolve().parents[1] / "summarize-dev-acceptance.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class DevelopmentAcceptanceTests(unittest.TestCase):
    # Exercise actual same-job evidence, not a second invented report schema.
    @classmethod
    def setUpClass(cls):
        cls.expected = os.environ["GITHUB_SHA"]
        root = Path(os.environ["RUNNER_TEMP"])
        cls.raw = {k: (root / filename).read_bytes() for k, (filename, _) in m.REPORTS.items()}

    def changed(self, name, change):
        raw = dict(self.raw)
        value = json.loads(raw[name])
        change(value)
        raw[name] = json.dumps(value).encode()
        return raw

    def test_complete_runner_evidence(self):
        r = m.summarize(self.raw, self.expected)
        self.assertEqual(r["inputReportsChecked"], 8)
        self.assertEqual(r["guiCasesPending"], 20)
        self.assertEqual(r["physicalControlGatesSatisfied"], 0)
        for k in ("ciConclusionIndependentlyVerified", "sourceAuthenticityVerified",
                  "manualAcceptancePerformed", "physicalMachineVerified", "releaseAuthorized", "executionAuthorized"):
            self.assertIs(r[k], False)

    def test_missing_and_wrong_revision(self):
        raw = dict(self.raw)
        del raw["monitor"]
        with self.assertRaises(m.Error):
            m.summarize(raw, self.expected)
        with self.assertRaises(m.Error):
            m.summarize(self.changed("monitor", lambda v: v.update(revision="future")), self.expected)

    def test_commit_and_package_mismatch(self):
        with self.assertRaises(m.Error):
            m.summarize(self.raw, "0" * 40)
        with self.assertRaises(m.Error):
            m.summarize(self.changed("security", lambda v: v.update(executableSHA256="0" * 64)), self.expected)

    def test_host_digest_binding(self):
        with self.assertRaises(m.Error):
            m.summarize(self.changed("host", lambda v: v.update(collectedAtUTC="changed")), self.expected)

    def test_no_authority_promotion(self):
        for name, key in (("app", "physicalControlAvailable"), ("host", "nativeControlImplemented"),
                          ("security", "releaseAuthorized"), ("gui", "physicalMachineVerified"),
                          ("monitor", "physicalPolicyAvailable"), ("performance", "energyMeasured"),
                          ("control", "executionAuthorized"), ("recovery", "filesDeleted")):
            with self.subTest(name=name), self.assertRaises(m.Error):
                m.summarize(self.changed(name, lambda v: v.update({key: True})), self.expected)

    def test_manual_acceptance_and_control_gates_not_promoted(self):
        with self.assertRaises(m.Error):
            m.summarize(self.changed("gui", lambda v: v.update(result="operatorReportedPass")), self.expected)
        with self.assertRaises(m.Error):
            m.summarize(self.changed("control", lambda v: v["gates"][0].update(satisfied=True)), self.expected)


if __name__ == "__main__":
    unittest.main()
