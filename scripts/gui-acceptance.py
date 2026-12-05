#!/usr/bin/env python3
"""Create/validate operator-reported GUI evidence; never launch or automate GUI."""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import sys

spec = importlib.util.spec_from_file_location("packager", Path(__file__).with_name("package-dev-app.py"))
packager = importlib.util.module_from_spec(spec)
spec.loader.exec_module(packager)
require = packager.require
Error = packager.Error
REVISION = "CG-P07-003-v1"
CLASSES = ("appleSiliconNotebook", "intelNotebook", "desktop", "macOSVM")
# Stable case IDs. Procedure and expected observations are in the companion doc.
CASES = (
    "GUI-001", "GUI-002", "GUI-003", "GUI-004", "GUI-005",
    "GUI-006", "GUI-007", "GUI-008", "GUI-009", "GUI-010",
    "GUI-011", "GUI-012", "GUI-013", "GUI-014", "GUI-015",
    "GUI-016", "GUI-017", "GUI-018", "GUI-019", "GUI-020",
)
STATUSES = ("pending", "pass", "fail", "notApplicable")


def identity(package, expected):
    m = packager.verify(package, expected)
    return {"sourceCommit": expected, "sourceTree": m["sourceTree"],
            "architecture": m["architecture"],
            "manifestSHA256": packager.digest(package / "manifest.json"),
            "executableSHA256": m["files"][packager.EXEC]["sha256"]}


def template(package, expected):
    return {
        "schemaVersion": 1, "revision": REVISION,
        "package": identity(package, expected),
        "host": {"machineClass": None, "osVersion": None, "osBuild": None,
                 "displayCount": None, "batteryPresent": None},
        "results": {case: {"status": "pending", "note": ""} for case in CASES},
        "operatorAcknowledged": False,
    }


def validate(report, expected_identity):
    require(isinstance(report, dict) and set(report) == {
        "schemaVersion", "revision", "package", "host", "results", "operatorAcknowledged"
    }, "Unexpected report fields")
    require(type(report["schemaVersion"]) is int and report["schemaVersion"] == 1
            and report["revision"] == REVISION, "Unexpected report schema")
    require(report["package"] == expected_identity, "Report does not match package")
    require(type(report["operatorAcknowledged"]) is bool, "Invalid acknowledgement")
    h = report["host"]
    require(isinstance(h, dict) and set(h) == {
        "machineClass", "osVersion", "osBuild", "displayCount", "batteryPresent"
    }, "Unexpected host fields")
    require(h["machineClass"] is None or h["machineClass"] in CLASSES, "Unknown host class")
    for key, pattern in (("osVersion", r"[0-9]{1,3}(?:\.[0-9]{1,3}){0,2}"),
                         ("osBuild", r"[A-Za-z0-9]{1,32}")):
        require(h[key] is None or (isinstance(h[key], str) and re.fullmatch(pattern, h[key])),
                "Invalid host " + key)
    count = h["displayCount"]
    require(count is None or (type(count) is int and 1 <= count <= 16), "Invalid display count")
    present = h["batteryPresent"]
    require(present is None or type(present) is bool, "Invalid battery presence")
    results = report["results"]
    require(isinstance(results, dict) and set(results) == set(CASES), "Unexpected case IDs")
    totals = dict.fromkeys(STATUSES, 0)
    for case in CASES:
        row = results[case]
        require(isinstance(row, dict) and set(row) == {"status", "note"}, "Unexpected case fields")
        status, note = row["status"], row["note"]
        require(status in STATUSES and isinstance(note, str) and len(note) <= 240
                and all(c.isprintable() for c in note), "Invalid case result")
        if status in ("fail", "notApplicable"):
            require(bool(note.strip()), "Failure or skip requires a reason")
        if status == "notApplicable":
            require((case == "GUI-014" and count == 1)
                    or (case == "GUI-003" and present is False)
                    or (case == "GUI-004" and present is True), "Case cannot be skipped")
        if status == "pass":
            require(case != "GUI-014" or (count is not None and count >= 2),
                    "Multiple displays required")
            require(case != "GUI-003" or present is True, "Present battery required")
            require(case != "GUI-004" or present is False, "Absent battery required")
        totals[status] += 1
    complete_host = all(h[k] is not None for k in h)
    if totals["fail"]:
        outcome = "operatorReportedFailure"
    elif totals["pending"] or not complete_host or not report["operatorAcknowledged"]:
        outcome = "pendingOperatorReview"
    else:
        outcome = "operatorReportedPass"
    return {
        "schemaVersion": 1, "revision": REVISION, "package": expected_identity,
        "result": outcome, "counts": totals, "hostFieldsComplete": complete_host,
        "operatorAcknowledged": report["operatorAcknowledged"],
        "independentlyVerified": False, "physicalMachineVerified": False,
        "executionAuthorized": False, "releaseAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, required=True)
    parser.add_argument("--expected-commit", required=True)
    parser.add_argument("--validate", type=Path, help="Read completed operator report instead of generating template")
    args = parser.parse_args()
    try:
        if args.validate is None:
            output = template(args.package, args.expected_commit)
        else:
            with args.validate.open("rb") as f:
                raw = f.read(65537)
            require(len(raw) <= 65536, "Report too large")
            report = packager.evidence.parse_inventory(raw)
            output = validate(report, identity(args.package, args.expected_commit))
        print(json.dumps(output, indent=2, sort_keys=True, ensure_ascii=False, allow_nan=False))
        # A valid pending/failing record is evidence, not a passed acceptance.
        return 0
    except (Error, OSError, ValueError, TypeError, UnicodeError, KeyError) as exc:
        print("GUI evidence rejected: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
