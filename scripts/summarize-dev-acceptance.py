#!/usr/bin/env python3
"""Summarize P07 CI smoke evidence. No release or hardware authorization."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys

spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("collect-readonly-evidence.py"))
e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e)
require, Error = e.require, e.EvidenceError
REVISION = "CG-P07-010-v1"
REPORTS = {
    "app": ("cg-app-check.json", None),
    "host": ("cg-readonly-evidence.json", "CG-P07-001-v1"),
    "security": ("cg-security-audit.json", "CG-P07-007-v2"),
    "gui": ("cg-gui-summary.json", "CG-P07-003-v1"),
    "monitor": ("cg-monitor-summary.json", "CG-P07-004-v1"),
    "performance": ("cg-performance.json", "CG-P07-005-v1"),
    "control": ("cg-control-review.json", "CG-P07-008-v1"),
    "recovery": ("cg-recovery-summary.json", "CG-P07-009-v1"),
}


def flags(report, false=(), true=()):
    require(all(report.get(k) is False for k in false)
            and all(report.get(k) is True for k in true), "Unexpected capability or authority flag")


def sha(value, length=64):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{%d}" % length, value) is not None


def summarize(raw, expected):
    require(sha(expected, 40), "Expected full reviewed commit SHA")
    require(set(raw) == set(REPORTS), "Incomplete evidence set")
    reports = {}
    for name, (_, revision) in REPORTS.items():
        report = e.parse_inventory(raw[name])
        require(type(report.get("schemaVersion")) is int and report["schemaVersion"] == 1,
                "Unexpected schema: " + name)
        require(revision is None or report.get("revision") == revision, "Unexpected revision: " + name)
        reports[name] = report
    a, h, s, g, m, f, c, b = (reports[k] for k in REPORTS)
    for name in ("host", "security", "performance", "control"):
        require(reports[name].get("sourceCommit") == expected, "Commit mismatch: " + name)
    for name in ("host", "security", "monitor", "performance", "control", "recovery"):
        require(reports[name].get("qualification") == "pendingOperatorReview", "Unexpected qualification: " + name)
    flags(a, ("physicalControlAvailable", "monitoringConnected", "notificationDeliveryAvailable",
              "nativeLEDControlAvailable", "helperInstallationAvailable", "executionAuthorized",
              "notificationAuthorizationRequestAvailable", "loginItemMutationAvailable"),
          ("agentBundle", "monitoringImplemented", "policySimulationOnly", "notificationSimulationOnly",
           "magSafeSimulationOnly", "loginItemStatusInspectionImplemented"))
    require(a["bundleIdentifier"] == "org.chargeguard.development"
            and set(a["supportedInterfaceLanguages"]) == {"zh-Hant", "zh-Hans", "en"}, "Unexpected app identity")
    flags(h, ("guiAcceptancePerformed", "physicalMachineVerified", "executionAuthorized",
              "nativeControlImplemented", "notificationDeliveryAvailable", "nativeLEDControlAvailable",
              "helperInstallationAvailable"), ("freshScratchBuildCompleted", "sourceChecksPassed"))
    require(h["inventory"]["battery"]["source"] == "ioPowerSources"
            and h["inventory"]["physicalControlBlockers"] == sorted(e.BLOCKERS), "Host evidence mismatch")
    flags(s, ("bundleSignatureVerified", "distributionSigned", "notarized", "gatekeeperAccepted",
              "physicalMachineVerified", "releaseAuthorized", "executionAuthorized"),
          ("developmentPackageIntegrityMatched",))
    require(s["signatureScope"] == "standaloneExactByteCopy" and len(set(s["blockers"])) == 10,
            "Unexpected security scope")
    signature = s["signature"]
    if signature["signatureObservation"] == "adHoc":
        flags(signature, true=("executableSignatureVerified", "entitlementsInspected"))
        require(type(signature["entitlementCount"]) is int and signature["entitlementCount"] == 0,
                "Unexpected entitlement")
    else:
        require(signature["signatureObservation"] == "unsigned" and signature["entitlementCount"] is None,
                "Unexpected signature kind")
        flags(signature, ("executableSignatureVerified", "entitlementsInspected"))
    package = g["package"]
    require(package["sourceCommit"] == expected and sha(package["sourceTree"], 40)
            and package["architecture"] in ("arm64", "x86_64")
            and sha(package["manifestSHA256"]) and sha(package["executableSHA256"])
            and package["executableSHA256"] == s["executableSHA256"], "Package identity mismatch")
    flags(g, ("operatorAcknowledged", "independentlyVerified", "physicalMachineVerified",
              "executionAuthorized", "releaseAuthorized", "hostFieldsComplete"))
    require(g["result"] == "pendingOperatorReview"
            and g["counts"] == {"pending": 20, "pass": 0, "fail": 0, "notApplicable": 0},
            "Expected untouched CI GUI template")
    flags(m, ("sourceCommitIndependentlyVerified", "physicalMachineVerified", "guiAcceptancePerformed",
              "physicalPolicyAvailable", "executionAuthorized"), ("structureValidated",))
    require(m["operatorDeclaredSourceCommit"] == expected and m["rows"] == 2
            and sha(m["traceSHA256"]), "Unexpected monitor smoke report")
    flags(f, ("guiMeasured", "energyMeasured", "physicalMachineVerified", "executionAuthorized"),
          ("childExitedNormally",))
    require(f["measurementTarget"] == "readOnlyCLI" and f["buildConfiguration"] == "release"
            and f["requestedDurationSeconds"] == 5 and f["reconciliationIntervalSeconds"] == 1
            and f["completionReason"] == "durationReached" and f["elapsedMonotonicSeconds"] >= 5
            and f["peakResidentBytes"] > 0 and sha(f["executableSHA256"]) and sha(f["traceSHA256"]),
            "Unexpected performance smoke report")
    flags(c, ("sourceAuthenticityVerified", "physicalMachineVerified", "nativeControlImplemented",
              "executionAuthorized", "releaseAuthorized"))
    require(c["inputSHA256"] == hashlib.sha256(raw["host"]).hexdigest()
            and c["gateCounts"] == {"satisfied": 0, "required": 9}
            and len(c["gates"]) == 9 and {v["blocker"] for v in c["gates"]} == e.BLOCKERS
            and all(v["satisfied"] is False for v in c["gates"]), "Control evidence mismatch")
    require(len(c["capabilities"]) == 9
            and {v["capability"] for v in c["capabilities"]} == e.CAPABILITIES - {"readBattery"}
            and all(v["status"] == "blocked" and v["executionAuthorized"] is False for v in c["capabilities"]),
            "Unexpected control capability")
    flags(b, ("domainAuthenticityVerified", "automaticMigrationAvailable", "preferencesModified",
              "filesDeleted", "systemSettingsModified", "hardwareRestorationVerified",
              "executionAuthorized", "releaseAuthorized"))
    require(b["declaredDomain"] == "org.chargeguard.development"
            and b["mode"] == "manualRecoveryWorksheet" and len(b["groups"]) == 5
            and b["ignoredFieldCount"] == 1, "Unexpected recovery fixture")
    general = [v for v in b["groups"] if v["key"] == "ChargeGuard.general.v1"]
    require(len(general) == 1 and general[0]["state"] == "validatedV1"
            and general[0]["validatedBackup"]["introductionRead"] is True
            and general[0]["suggestedManualRecovery"]["introductionRead"] is False,
            "Recovery fixture mismatch")
    return {
        "schemaVersion": 1, "revision": REVISION, "sourceCommit": expected,
        "mode": "ciSmokeEvidenceOnly", "inputReportsChecked": len(REPORTS),
        "reportSHA256": {k: hashlib.sha256(v).hexdigest() for k, v in raw.items()},
        "package": package, "guiCasesPending": 20, "physicalControlGatesSatisfied": 0,
        "physicalControlGatesRequired": 9, "releaseBlockers": s["blockers"],
        "qualification": "pendingOperatorReview", "evidenceConsistencyChecked": True,
        "ciConclusionIndependentlyVerified": False, "sourceAuthenticityVerified": False,
        "manualAcceptancePerformed": False, "physicalMachineVerified": False,
        "releaseAuthorized": False, "executionAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected-commit", required=True)
    parser.add_argument("--reports-directory", required=True, type=Path)
    args = parser.parse_args()
    try:
        raw = {}
        for name, (filename, _) in REPORTS.items():
            with (args.reports_directory / filename).open("rb") as f:
                raw[name] = f.read(e.MAX_REPORT_BYTES + 1)
        print(json.dumps(summarize(raw, args.expected_commit), indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (Error, OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError) as exc:
        print("Development acceptance summary failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
