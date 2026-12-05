#!/usr/bin/env python3
"""Offline gap review of P07-001 evidence. Never authorizes or executes control."""
import argparse
import datetime
import hashlib
import importlib.util
import json
import math
from pathlib import Path
import re
import sys

spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("collect-readonly-evidence.py"))
e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e)
require, Error = e.require, e.EvidenceError
REVISION = "CG-P07-008-v1"
FLAGS = ("guiAcceptancePerformed", "physicalMachineVerified", "executionAuthorized",
         "nativeControlImplemented", "notificationDeliveryAvailable",
         "nativeLEDControlAvailable", "helperInstallationAvailable")
PROFILE_ARCH = {
    "appleSiliconNativeResearch": "arm64", "appleSiliconLegacyResearch": "arm64",
    "intelT2Research": "x86_64", "intelNonT2Research": "x86_64",
}
GATES = {
    "nativeControlImplementationMissing": "reviewedTypedNativeBackend",
    "modelAndFirmwareEvidenceMissing": "exactModelOSBuildFirmwareAndBackendRevision",
    "independentPhysicalReadbackMissing": "independentCapabilitySpecificReadback",
    "originalSystemStateAndRestorationUnverified": "originalStateCaptureAndVerifiedRestoration",
    "productionPeerAuthenticationMissing": "signedPeerIdentityAndActiveConsoleAuthorization",
    "protectedSingleWriterAndCrashRecoveryUnverified": "exclusiveWriterAndDurableRecovery",
    "competingControllerDetectionMissing": "competingControllerDetectionAndSafeRefusal",
    "physicalAcceptanceNotPerformed": "boundedCapabilitySpecificPhysicalAcceptance",
    "explicitOperatorAuthorizationRequired": "separateExplicitOperatorAuthorization",
}
CAPABILITY_EVIDENCE = {
    "inhibitCharge": "chargingPermissionAndActualCharging",
    "allowCharge": "chargingPermissionAndThermalSafety",
    "restoreSystem": "originalSystemSettingsAndOwnershipReleased",
    "forceDischarge": "adapterConnectionSupplyModeSOCAndSafeRestoration",
    "restoreAdapter": "adapterSupplyRestoredWithoutUnsafeCharging",
    "hardwareLimit": "nativeSettingReadbackAndOriginalLimitRestoration",
    "thermalHold": "qualifiedTemperatureAndIndependentChargingReadback",
    "sleepHandling": "sleepWakeEpochAndVerifiedRestoration",
    "magSafeLED": "actualCableLEDReadbackAndOriginalState",
}


def exact_keys(value, keys):
    require(isinstance(value, dict) and set(value) == set(keys), "Unexpected evidence fields")


def validate(raw, expected):
    require(isinstance(expected, str) and re.fullmatch(r"[0-9a-f]{40}", expected),
            "Expected full reviewed commit SHA")
    report = e.parse_inventory(raw)
    exact_keys(report, ("schemaVersion", "revision", "sourceCommit", "collectedAtUTC",
                        "swiftVersion", "freshScratchBuildCompleted", "sourceChecksPassed",
                        "inventory", "qualification") + FLAGS)
    require(type(report["schemaVersion"]) is int and report["schemaVersion"] == 1
            and report["revision"] == e.REVISION and report["sourceCommit"] == expected,
            "Unexpected evidence identity")
    require(report["freshScratchBuildCompleted"] is True and report["sourceChecksPassed"] is True
            and report["qualification"] == "pendingOperatorReview"
            and all(report[k] is False for k in FLAGS), "Unexpected qualification or authority")
    timestamp = report["collectedAtUTC"]
    require(isinstance(timestamp, str) and len(timestamp) <= 64, "Invalid collection timestamp")
    date = datetime.datetime.fromisoformat(timestamp)
    require(date.utcoffset() == datetime.timedelta(0), "Expected UTC timestamp")
    swift = report["swiftVersion"]
    require(isinstance(swift, str) and len(swift) <= 256 and "Swift version" in swift
            and all(c.isprintable() for c in swift), "Invalid toolchain description")
    inv = report["inventory"]
    exact_keys(inv, ("host", "identityConsistent", "researchProfile", "observation",
                     "battery", "physicalControlBlockers"))
    require(inv["physicalControlBlockers"] == sorted(GATES)
            and set(GATES) == e.BLOCKERS, "Unexpected physical control gate set")
    host, battery = inv["host"], inv["battery"]
    exact_keys(host, ("model", "osVersion", "osBuild", "hardwareArchitecture", "processArchitecture", "translated"))
    exact_keys(battery, ("source", "presence", "chargePercent", "powerSource", "isCharging"))
    e.token(host["model"], r"[A-Za-z0-9_,.-]+", nullable=True)
    e.token(host["osVersion"], r"[0-9]+(?:\.[0-9]+){0,2}")
    e.token(host["osBuild"], r"[A-Za-z0-9]+", nullable=True)
    arch, process, translated = host["hardwareArchitecture"], host["processArchitecture"], host["translated"]
    require(arch in ("arm64", "x86_64", "unknown") and process in ("arm64", "x86_64", "unknown")
            and (translated is None or type(translated) is bool), "Invalid architecture observation")
    consistent = inv["identityConsistent"]
    require(type(consistent) is bool and battery["source"] == "ioPowerSources", "Invalid source evidence")
    presence, power, soc, charging = (battery[k] for k in ("presence", "powerSource", "chargePercent", "isCharging"))
    require(presence in ("present", "absent", "unknown") and power in ("adapter", "battery", "unknown")
            and (soc is None or (type(soc) in (int, float) and 0 <= soc <= 100 and math.isfinite(soc)))
            and (charging is None or type(charging) is bool), "Invalid battery observation")
    require(presence == "present" or (soc is None and charging is None and power == "unknown"),
            "Battery values without presence")
    require(not (power == "battery" and charging is True)
            and (power != "unknown" or charging is None), "Contradictory power observation")
    observation = ("identityChanged" if not consistent else "noInternalBattery" if presence == "absent"
                   else "batteryObserved" if presence == "present" and soc is not None else "incomplete")
    require(inv["observation"] == observation, "Inconsistent observation classification")
    profile = inv["researchProfile"]
    require(profile == "readOnlyFallback" or profile in PROFILE_ARCH, "Unknown research profile")
    if not consistent:
        require(profile == "readOnlyFallback" and presence == "unknown", "Changed identity retained evidence")
    if profile in PROFILE_ARCH:
        require(consistent and observation == "batteryObserved" and arch == PROFILE_ARCH[profile]
                and host["model"] is not None and host["osBuild"] is not None
                and power != "unknown" and charging is not None, "Inconsistent research candidate")
        version = tuple(int(v) for v in host["osVersion"].split("."))
        require(len(version) == 3 and version[0] >= 13, "Candidate OS outside research scope")
        if arch == "arm64":
            require((profile == "appleSiliconNativeResearch") == (version[:2] >= (26, 4)),
                    "Candidate native limit version mismatch")
        else:
            require(process == "x86_64" and translated is not True, "Invalid Intel research process")
        model = host["model"].lower()
        require(not model.startswith(("virtualmac", "vmware", "parallels", "virtualbox",
                                      "macpro", "imac", "macmini", "macstudio")),
                "Desktop or virtual model cannot be a research candidate")
    return {
        "schemaVersion": 1, "revision": REVISION, "sourceCommit": expected,
        "inputSHA256": hashlib.sha256(raw).hexdigest(),
        "reportedResearchProfile": profile, "reportedObservation": observation,
        "reportedHost": host,
        "reviewDisposition": "researchOnly" if profile in PROFILE_ARCH else "readOnlyFallback",
        "sourceAuthenticityVerified": False, "physicalMachineVerified": False,
        "gates": [{"blocker": k, "requiredEvidence": v, "satisfied": False}
                  for k, v in GATES.items()],
        "gateCounts": {"satisfied": 0, "required": len(GATES)},
        "capabilities": [{"capability": k, "status": "blocked",
                          "requiredSpecificEvidence": v, "executionAuthorized": False}
                         for k, v in CAPABILITY_EVIDENCE.items()],
        "qualification": "pendingOperatorReview", "nativeControlImplemented": False,
        "executionAuthorized": False, "releaseAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--expected-commit", required=True)
    args = parser.parse_args()
    try:
        with args.evidence.open("rb") as f:
            raw = f.read(e.MAX_REPORT_BYTES + 1)
        print(json.dumps(validate(raw, args.expected_commit), indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (Error, OSError, ValueError, TypeError, KeyError, OverflowError, AttributeError) as exc:
        print("Control eligibility review failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
