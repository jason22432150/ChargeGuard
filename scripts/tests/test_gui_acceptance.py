import copy
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / "gui-acceptance.py"
spec = importlib.util.spec_from_file_location("gui", path)
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
IDENTITY = {"sourceCommit": "a" * 40, "sourceTree": "b" * 40, "architecture": "arm64",
            "manifestSHA256": "c" * 64, "executableSHA256": "d" * 64}


class GUITests(unittest.TestCase):
    def setUp(self):
        with patch.object(g, "identity", return_value=IDENTITY):
            self.r = g.template(Path("/unused"), "a" * 40)

    def validate(self):
        return g.validate(self.r, IDENTITY)

    def complete(self, present=True, displays=1):
        self.r["host"].update(machineClass="appleSiliconNotebook", osVersion="27.2.1",
                              osBuild="26B131", displayCount=displays, batteryPresent=present)
        self.r["operatorAcknowledged"] = True
        for row in self.r["results"].values():
            row["status"] = "pass"
        self.r["results"]["GUI-004" if present else "GUI-003"] = {
            "status": "notApplicable", "note": "Different battery presence"}
        if displays == 1:
            self.r["results"]["GUI-014"] = {"status": "notApplicable", "note": "One display"}

    def test_template_is_entirely_pending(self):
        result = self.validate()
        self.assertEqual(result["counts"]["pending"], 20)
        self.assertEqual(result["result"], "pendingOperatorReview")
        self.assertFalse(result["independentlyVerified"])

    def test_operator_pass_is_not_physical_or_release_acceptance(self):
        self.complete()
        result = self.validate()
        self.assertEqual(result["result"], "operatorReportedPass")
        self.assertEqual(result["counts"]["pass"], 18)
        for k in ("independentlyVerified", "physicalMachineVerified", "executionAuthorized", "releaseAuthorized"):
            self.assertIs(result[k], False)

    def test_missing_acknowledgement_or_metadata_stays_pending(self):
        self.complete()
        self.r["operatorAcknowledged"] = False
        self.assertEqual(self.validate()["result"], "pendingOperatorReview")
        self.r["operatorAcknowledged"] = True
        self.r["host"]["osBuild"] = None
        self.assertEqual(self.validate()["result"], "pendingOperatorReview")

    def test_failure_wins_over_pending(self):
        self.r["results"]["GUI-001"] = {"status": "fail", "note": "Window not visible"}
        self.assertEqual(self.validate()["result"], "operatorReportedFailure")
        self.r["results"]["GUI-001"]["note"] = " "
        with self.assertRaises(g.Error):
            self.validate()

    def test_mandatory_case_cannot_be_skipped(self):
        self.r["results"]["GUI-001"] = {"status": "notApplicable", "note": "Skip"}
        with self.assertRaises(g.Error):
            self.validate()

    def test_display_case_must_match_host(self):
        self.complete(displays=2)
        self.assertEqual(self.validate()["result"], "operatorReportedPass")
        self.r["results"]["GUI-014"] = {"status": "notApplicable", "note": "Skip"}
        with self.assertRaises(g.Error):
            self.validate()

    def test_absent_battery_case_is_independent(self):
        self.complete(present=False)
        self.r["host"]["machineClass"] = "desktop"
        self.assertEqual(self.validate()["result"], "operatorReportedPass")
        self.r["results"]["GUI-003"]["status"] = "pass"
        with self.assertRaises(g.Error):
            self.validate()

    def test_package_binding_rejects_changed_manifest(self):
        self.r["package"] = dict(IDENTITY, manifestSHA256="e" * 64)
        with self.assertRaises(g.Error):
            self.validate()

    def test_unknown_fields_cases_and_authority_injection_rejected(self):
        self.r["executionAuthorized"] = True
        with self.assertRaises(g.Error):
            self.validate()
        del self.r["executionAuthorized"]
        self.r["results"]["GUI-021"] = {"status": "pass", "note": ""}
        with self.assertRaises(g.Error):
            self.validate()

    def test_invalid_host_note_and_status_rejected(self):
        self.r["host"]["displayCount"] = True
        with self.assertRaises(g.Error):
            self.validate()
        self.r["host"]["displayCount"] = 1
        self.r["results"]["GUI-001"]["note"] = "x" * 241
        with self.assertRaises(g.Error):
            self.validate()
        self.r["results"]["GUI-001"] = {"status": "success", "note": ""}
        with self.assertRaises(g.Error):
            self.validate()


if __name__ == "__main__":
    unittest.main()
