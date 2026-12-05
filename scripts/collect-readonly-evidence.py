#!/usr/bin/env python3
"""Operator-run, unprivileged evidence collection. Not a hardware attestation."""
import argparse
import datetime
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

REVISION = "CG-P07-001-v1"
BLOCKERS = {
    "nativeControlImplementationMissing",
    "modelAndFirmwareEvidenceMissing",
    "independentPhysicalReadbackMissing",
    "originalSystemStateAndRestorationUnverified",
    "productionPeerAuthenticationMissing",
    "protectedSingleWriterAndCrashRecoveryUnverified",
    "competingControllerDetectionMissing",
    "physicalAcceptanceNotPerformed",
    "explicitOperatorAuthorizationRequired",
}
CAPABILITIES = {
    "readBattery", "inhibitCharge", "allowCharge", "restoreSystem",
    "forceDischarge", "restoreAdapter", "hardwareLimit", "thermalHold",
    "sleepHandling", "magSafeLED",
}
MAX_REPORT_BYTES = 262144


class EvidenceError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def token(value, pattern, nullable=False):
    if value is None and nullable:
        return None
    require(isinstance(value, str) and len(value) <= 64
            and re.fullmatch(pattern, value) is not None, "Invalid host field")
    return value


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON field")
        result[key] = value
    return result


def reject_constant(_):
    raise EvidenceError("Nonfinite JSON constant")


def parse_inventory(raw):
    require(len(raw) <= MAX_REPORT_BYTES, "Inventory exceeds size limit")
    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object,
                           parse_constant=reject_constant)
        require(isinstance(value, dict), "Invalid inventory root")
        return value
    except (UnicodeError, ValueError, RecursionError) as exc:
        raise EvidenceError("Invalid inventory JSON") from exc


def summarize_inventory(report):
    """Project only explicitly allowlisted fields; no raw registry dump."""
    try:
        require(type(report["schemaVersion"]) is int and report["schemaVersion"] == 1
                and report["revision"] == "CG-P04-010-v1", "Unknown inventory schema")
        for key in ("nativeControlImplemented", "physicalMachineVerified", "executionAuthorized"):
            require(report[key] is False, "Unexpected hardware authority")
        blockers = report["blockers"]
        require(isinstance(blockers, list) and len(blockers) == len(BLOCKERS)
                and set(blockers) == BLOCKERS, "Unexpected physical control blockers")
        diagnostic = report["diagnostic"]
        require(type(diagnostic["schemaVersion"]) is int and diagnostic["schemaVersion"] == 1,
                "Unknown diagnostic schema")
        capabilities = diagnostic["capabilities"]
        require(isinstance(capabilities, list) and len(capabilities) == len(CAPABILITIES)
                and {c["capability"] for c in capabilities} == CAPABILITIES
                and all(c["controlAuthorized"] is False for c in capabilities),
                "Unexpected capability authority")
        host, snapshot = diagnostic["host"], diagnostic["snapshot"]
        require(host["platform"] == "macOS", "Expected macOS host")
        require(snapshot["source"] == "ioPowerSources", "Expected system observation")
        presence = snapshot["presence"]
        power = snapshot["powerSource"]
        require(presence in ("present", "absent", "unknown"), "Invalid battery presence")
        require(power in ("adapter", "battery", "unknown"), "Invalid power source")
        soc = snapshot.get("chargePercent")
        require(soc is None or (type(soc) in (int, float) and 0 <= soc <= 100
                and math.isfinite(soc)), "Invalid charge percentage")
        charging = snapshot.get("isCharging")
        require(charging is None or type(charging) is bool, "Invalid charging flag")
        require(presence == "present" or (soc is None and charging is None and power == "unknown"),
                "Unexpected telemetry without present battery")
        consistent = report["identityConsistent"]
        require(type(consistent) is bool, "Invalid identity consistency")
        require(report["reason"] in ("researchCandidate", "identityChanged", "fallback"),
                "Unexpected inventory reason")
        require(consistent == (report["reason"] != "identityChanged"), "Inconsistent identity report")
        profile = report["profile"]
        require(profile in ("appleSiliconNativeResearch", "appleSiliconLegacyResearch",
                            "intelT2Research", "intelNonT2Research", "readOnlyFallback"),
                "Invalid research profile")
        require((profile != "readOnlyFallback") == (report["reason"] == "researchCandidate"),
                "Inconsistent research profile")
        for key in ("hardwareArchitecture", "processArchitecture"):
            require(host[key] in ("arm64", "x86_64", "unknown"), "Unknown architecture value")
        translated = host.get("translated")
        require(translated is None or type(translated) is bool, "Invalid translation flag")
        if not consistent:
            observation = "identityChanged"
        elif presence == "absent":
            observation = "noInternalBattery"
        elif presence != "present" or soc is None:
            observation = "incomplete"
        else:
            observation = "batteryObserved"
        # Do not publish contradictory power/charging as a valid claim.
        if not consistent or (power == "battery" and charging is True) or power == "unknown":
            power, charging = "unknown", None
        return {
            "host": {
                "model": token(host.get("model"), r"[A-Za-z0-9_,.-]+", nullable=True),
                "osVersion": token(host["osVersion"], r"[0-9]+(?:\.[0-9]+){0,2}"),
                "osBuild": token(host.get("osBuild"), r"[A-Za-z0-9]+", nullable=True),
                "hardwareArchitecture": host["hardwareArchitecture"],
                "processArchitecture": host["processArchitecture"],
                "translated": translated,
            },
            "identityConsistent": consistent,
            "researchProfile": profile,
            "observation": observation,
            "battery": {
                "source": "ioPowerSources",
                "presence": presence if consistent else "unknown",
                "chargePercent": soc if consistent else None,
                "powerSource": power,
                "isCharging": charging,
            },
            "physicalControlBlockers": sorted(BLOCKERS),
        }
    except (KeyError, TypeError, AttributeError) as exc:
        raise EvidenceError("Missing or invalid inventory fields") from exc


def run(root, args, timeout):
    # Fixed argv only; no shell. Output bound is checked after child exits.
    try:
        result = subprocess.run(args, cwd=root, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise EvidenceError("Command failed or timed out: " + args[0]) from exc
    require(result.returncode == 0, "Command failed: " + args[0])
    require(len(result.stdout) <= MAX_REPORT_BYTES, "Command output exceeds limit")
    return result.stdout


def check_source(root, expected):
    actual = run(root, ["git", "rev-parse", "--verify", "HEAD"], 10).decode("ascii").strip()
    require(actual == expected, "HEAD does not match expected commit")
    dirty = run(root, ["git", "status", "--porcelain=v1", "--untracked-files=all"], 15)
    require(not dirty, "Working tree must be clean (including nonignored untracked files)")


def collect(root, expected):
    require(sys.platform == "darwin", "macOS is required")
    require(os.geteuid() != 0, "Run as the normal logged-in user, not root")
    require(re.fullmatch(r"[0-9a-f]{40}", expected) is not None, "Expected full Git SHA")
    check_source(root, expected)
    swift_version = run(root, ["swift", "--version"], 30).decode("utf-8").splitlines()[0]
    require(len(swift_version) <= 256 and "Swift version" in swift_version, "Unrecognized Swift version")
    with tempfile.TemporaryDirectory(prefix="chargeguard-qualification-") as scratch:
        run(root, ["swift", "build", "--scratch-path", scratch, "--product", "chargeguard-cli"], 300)
        bin_path = Path(run(root, ["swift", "build", "--scratch-path", scratch,
                                  "--show-bin-path"], 30).decode("utf-8").strip()).resolve()
        cli = (bin_path / "chargeguard-cli").resolve()
        require(Path(scratch).resolve() in cli.parents and cli.is_file(), "Unexpected executable path")
        inventory = parse_inventory(run(root, [str(cli), "--hardware-acceptance"], 30))
        summary = summarize_inventory(inventory)
    check_source(root, expected)
    return {
        "schemaVersion": 1,
        "revision": REVISION,
        "sourceCommit": expected,
        "collectedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "swiftVersion": swift_version,
        "freshScratchBuildCompleted": True,
        "sourceChecksPassed": True,
        "inventory": summary,
        "qualification": "pendingOperatorReview",
        "guiAcceptancePerformed": False,
        "physicalMachineVerified": False,
        "executionAuthorized": False,
        "nativeControlImplemented": False,
        "notificationDeliveryAvailable": False,
        "nativeLEDControlAvailable": False,
        "helperInstallationAvailable": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected-commit", required=True, help="Full reviewed Git commit SHA")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    try:
        report = collect(root, args.expected_commit)
        print(json.dumps(report, indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (EvidenceError, UnicodeError, IndexError, OSError) as exc:
        print("Evidence collection failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
