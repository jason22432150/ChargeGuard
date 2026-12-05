#!/usr/bin/env python3
"""Validate a bounded read-only CLI thermal watch trace; never control the Mac."""
import argparse
import hashlib
import importlib.util
import json
import math
from pathlib import Path
import re
import sys
import uuid

spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("collect-readonly-evidence.py"))
evidence = importlib.util.module_from_spec(spec)
spec.loader.exec_module(evidence)
require, Error = evidence.require, evidence.EvidenceError
REVISION = "CG-P07-004-v1"
MAX_BYTES = 8 * 1024 * 1024
MAX_ROWS = 120


def number(value):
    return type(value) in (int, float) and 0 <= value <= 1e12 and math.isfinite(value)


def integer(value, expected):
    return type(value) is int and value == expected


def no_authority(value, keys):
    require(all(value.get(k) is False for k in keys), "Unexpected authority flag")


def validate(raw, expected):
    require(isinstance(expected, str) and re.fullmatch(r"[0-9a-f]{40}", expected),
            "Expected full reviewed commit SHA")
    require(0 < len(raw) <= MAX_BYTES and raw.endswith(b"\n"), "Empty, oversized or incomplete trace")
    lines = raw.splitlines()
    require(1 <= len(lines) <= MAX_ROWS, "Trace row count outside bounds")
    session, previous, generation, sleeping = None, None, 0, False
    last_power, last_window, epoch_start = None, None, None
    counts = dict.fromkeys(("startup", "powerEvent", "reconciliation", "sleep", "wake"), 0)
    paired, unpaired, power_changes, battery_observations, thermal_observations = 0, 0, 0, 0, 0
    for i, line in enumerate(lines, 1):
        row = evidence.parse_inventory(line)
        require(integer(row.get("schemaVersion"), 1), "Unknown trace schema")
        no_authority(row, ("executionAuthorized", "physicalPolicyAvailable"))
        b, t = row["battery"], row["thermal"]
        reason, stamp = b["reason"], b["stamp"]
        require(reason in counts and (reason == "startup") == (i == 1), "Invalid event reason")
        identifier = stamp["sessionID"]
        require(isinstance(identifier, str) and str(uuid.UUID(identifier)).lower() == identifier.lower(),
                "Invalid session ID")
        if session is None:
            session = identifier
        require(session == identifier and integer(stamp["sequence"], i), "Session or sequence changed")
        emitted, acquired = stamp["emittedAt"], stamp.get("acquiredAt")
        require(number(emitted) and (previous is None or emitted >= previous), "Invalid emission clock")
        generation += int(reason in ("sleep", "wake"))
        require(integer(stamp["generation"], generation), "Invalid generation")
        fresh, snapshot = b["freshness"], b.get("snapshot")
        require(fresh in ("fresh", "stale", "unavailable") and
                (fresh == "fresh") == isinstance(snapshot, dict) and
                (snapshot is None or isinstance(snapshot, dict)), "Invalid freshness envelope")
        if reason == "sleep":
            require(not sleeping and acquired is None and snapshot is None, "Invalid sleep boundary")
            sleeping, last_power, last_window = True, None, None
        else:
            require(number(acquired) and acquired <= emitted and
                    (previous is None or acquired >= previous) and
                    (not sleeping or reason == "wake"), "Invalid acquisition window")
            if reason == "wake":
                if sleeping:
                    paired += 1
                else:
                    unpaired += 1
                sleeping, last_power, last_window = False, None, None
                epoch_start = acquired
            if i == 1:
                epoch_start = acquired
        if snapshot is not None:
            require(snapshot["source"] == "ioPowerSources", "Non-system battery source")
            presence, power = snapshot["presence"], snapshot["powerSource"]
            soc, charging = snapshot.get("chargePercent"), snapshot.get("isCharging")
            require(presence in ("present", "absent", "unknown") and
                    power in ("adapter", "battery", "unknown"), "Invalid battery state")
            require(soc is None or (number(soc) and soc <= 100), "Invalid SOC")
            require(charging is None or type(charging) is bool, "Invalid charging flag")
            require(presence == "present" or (soc is None and charging is None and power == "unknown"),
                    "Values without present battery")
            if presence == "present" and soc is not None:
                battery_observations += 1
            if presence == "present" and power != "unknown" and not (power == "battery" and charging is True):
                if last_power is not None and last_power != power:
                    power_changes += 1
                last_power = power
            else:
                last_power = None
        else:
            last_power = None
        require(integer(t.get("schemaVersion"), 1) and t["mode"] == "registryDiagnostic"
                and integer(t["generation"], generation), "Invalid thermal envelope")
        no_authority(t, ("executionAuthorized", "physicalPolicyAvailable"))
        state, e, window = t["state"], t.get("evidence"), t.get("windowStartedAt")
        require(state in ("unavailable", "fresh", "stale", "sleeping"), "Invalid thermal state")
        require((state == "sleeping") == sleeping, "Thermal sleep state mismatch")
        if e is not None:
            require(isinstance(e, dict) and e["source"] == "registryCandidate", "Non-registry thermal evidence")
            no_authority(e, ("physicallyVerified", "usableForPhysicalPolicy", "executionAuthorized"))
            require(e["status"] in ("diagnosticOnly", "missing", "invalidValue", "invalidProvenance", "invalidClock"),
                    "Invalid thermal evidence status")
        if state == "fresh":
            require(snapshot is not None and snapshot["presence"] == "present" and e is not None
                    and e["status"] == "diagnosticOnly" and number(e.get("candidateCelsius"))
                    and 0 < e["candidateCelsius"] <= 90, "Missing valid thermal candidate")
            require(number(window) and epoch_start <= window <= acquired <= emitted
                    and emitted - window < 60, "Expired or pre-epoch thermal candidate")
            require(last_window is None or window >= last_window, "Thermal window regressed")
            last_window = window
            thermal_observations += 1
        else:
            require(window is None and (e is None or (state == "unavailable"
                    and e["status"] != "diagnosticOnly" and e.get("candidateCelsius") is None)),
                    "Invalid retained thermal evidence")
        counts[reason] += 1
        previous = emitted
    return {
        "schemaVersion": 1, "revision": REVISION, "operatorDeclaredSourceCommit": expected,
        "traceSHA256": hashlib.sha256(raw).hexdigest(), "eventCounts": counts,
        "rows": len(lines), "pairedSleepWake": paired, "wakeWithoutObservedSleep": unpaired,
        "endedSleeping": sleeping, "observedPowerTransitions": power_changes,
        "batteryObservations": battery_observations, "thermalDiagnosticObservations": thermal_observations,
        "structureValidated": True, "qualification": "pendingOperatorReview",
        "sourceCommitIndependentlyVerified": False, "physicalMachineVerified": False,
        "guiAcceptancePerformed": False, "physicalPolicyAvailable": False,
        "executionAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trace", type=Path, required=True)
    parser.add_argument("--expected-commit", required=True)
    args = parser.parse_args()
    try:
        with args.trace.open("rb") as f:
            raw = f.read(MAX_BYTES + 1)
        print(json.dumps(validate(raw, args.expected_commit), indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (Error, OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError) as exc:
        print("Trace validation failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
