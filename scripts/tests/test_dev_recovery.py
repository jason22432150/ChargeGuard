import copy
import importlib.util
import json
from pathlib import Path
import plistlib
import unittest

spec = importlib.util.spec_from_file_location("recovery", Path(__file__).resolve().parents[1] / "review-dev-recovery.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def record(value, version=1):
    return m.canonical({"schemaVersion": version, "preferences": value})


def fixture():
    v = copy.deepcopy(m.DEFAULTS)
    v["appearance"].update(hideMenuBar=True)
    v["appearance"]["menuBar"]["mode"] = "percentage"
    v["policyPreview"].update(previewEnabled=True, upper=90, dischargeAboveLimit=True,
                              inhibitBeforeSleep=True, thermalEnabled=True)
    v["notificationPreview"]["enabled"] = True
    v["magSafePreview"]["greenAtOrAboveLimit"] = True
    v["general"].update(language="english", introductionRead=True)
    return {key: record(v[name]) for key, name in m.KEYS.items()}


def review(values):
    return m.review(plistlib.dumps(values, fmt=plistlib.FMT_BINARY), m.DOMAIN)


def groups(r):
    return {m.KEYS[g["key"]]: g for g in r["groups"]}


class DevelopmentRecoveryTests(unittest.TestCase):
    def test_valid_backup_preserved_and_recovery_disables_opt_ins(self):
        r = review(fixture())
        g = groups(r)
        self.assertTrue(all(x["state"] == "validatedV1" for x in g.values()))
        for key, name in (("hideMenuBar", "appearance"), ("previewEnabled", "policyPreview"),
                          ("dischargeAboveLimit", "policyPreview"), ("inhibitBeforeSleep", "policyPreview"),
                          ("thermalEnabled", "policyPreview"), ("enabled", "notificationPreview"),
                          ("greenAtOrAboveLimit", "magSafePreview"), ("introductionRead", "general")):
            self.assertTrue(g[name]["validatedBackup"][key])
            self.assertFalse(g[name]["suggestedManualRecovery"][key])
        self.assertEqual(g["policyPreview"]["suggestedManualRecovery"]["upper"], 90)
        self.assertEqual(g["appearance"]["suggestedManualRecovery"]["menuBar"]["mode"], "percentage")
        self.assertEqual(g["general"]["suggestedManualRecovery"]["language"], "english")

    def test_absent_defaults_and_independent_groups(self):
        v = fixture()
        del v["ChargeGuard.general.v1"]
        g = groups(review(v))
        self.assertEqual(g["general"]["state"], "absent")
        self.assertIsNone(g["general"]["validatedBackup"])
        self.assertEqual(g["general"]["suggestedManualRecovery"], m.DEFAULTS["general"])
        self.assertEqual(g["policyPreview"]["state"], "validatedV1")

    def test_future_and_corrupt_data_not_migrated(self):
        v = fixture()
        v["ChargeGuard.general.v1"] = record(m.DEFAULTS["general"], 2)
        v["ChargeGuard.appearance.v1"] = b"PRIVATE_INVALID_RECORD"
        r = review(v)
        g = groups(r)
        self.assertEqual(g["general"]["state"], "unsupportedVersion")
        self.assertEqual(g["appearance"]["state"], "invalidOrOversized")
        self.assertTrue(g["general"]["preserveOriginalForReview"])
        self.assertTrue(g["appearance"]["preserveOriginalForReview"])
        self.assertNotIn("PRIVATE_INVALID_RECORD", json.dumps(r))
        self.assertIsNone(g["general"]["validatedBackup"])

    def test_invalid_policy_and_types_rejected(self):
        for key, value in (("lower", 90), ("upper", 24), ("maximumCelsius", 51),
                           ("hysteresisCelsius", 1), ("cooldownSeconds", 601),
                           ("previewEnabled", 1), ("lower", True)):
            p = copy.deepcopy(m.DEFAULTS["policyPreview"])
            p[key] = value
            self.assertEqual(m.inspect_record("policyPreview", record(p))[0], "invalidOrOversized")

    def test_unknown_fields_duplicate_and_noncanonical_rejected(self):
        value = dict(m.DEFAULTS["general"], executionAuthorized=True)
        for raw in (record(value), b'{"preferences":{"introductionRead":false,"language":"system","language":"english"},"schemaVersion":1}',
                    json.dumps({"schemaVersion": 1, "preferences": m.DEFAULTS["general"]}).encode(),
                    b"x" * 4097, True):
            self.assertEqual(m.inspect_record("general", raw)[0], "invalidOrOversized")

    def test_unrelated_and_future_keys_not_exported(self):
        v = fixture()
        v["OtherApp.secret"] = "PRIVATE_OTHER"
        v["ChargeGuard.general.v2"] = b"PRIVATE_FUTURE"
        r = review(v)
        self.assertEqual(r["ignoredFieldCount"], 2)
        self.assertEqual(r["unknownChargeGuardFieldCount"], 1)
        self.assertNotIn("PRIVATE_", json.dumps(r))
        self.assertEqual(len(r["groups"]), 5)

    def test_plist_size_domain_and_root_validation(self):
        for raw in (b"", b"x" * (m.MAX_PLIST + 1), b"not plist", plistlib.dumps([])):
            with self.assertRaises(m.Error):
                m.review(raw, m.DOMAIN)
        with self.assertRaises(m.Error):
            m.review(plistlib.dumps({}), "other.domain")

    def test_never_claims_mutation_authority_or_authenticity(self):
        r = review({})
        self.assertEqual(r["mode"], "manualRecoveryWorksheet")
        self.assertEqual(len(r["inputSHA256"]), 64)
        for key in ("domainAuthenticityVerified", "automaticMigrationAvailable", "preferencesModified",
                    "filesDeleted", "systemSettingsModified", "hardwareRestorationVerified",
                    "executionAuthorized", "releaseAuthorized"):
            self.assertIs(r[key], False)
        self.assertTrue(all(g["state"] == "absent" for g in r["groups"]))


if __name__ == "__main__":
    unittest.main()
