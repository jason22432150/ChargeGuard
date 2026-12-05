#!/usr/bin/env python3
"""Offline backup and recovery worksheet for exported development preferences."""
import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import sys

spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("collect-readonly-evidence.py"))
e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e)
require, Error = e.require, e.EvidenceError
REVISION = "CG-P07-009-v1"
DOMAIN = "org.chargeguard.development"
MAX_PLIST = 1024 * 1024
MAX_RECORD = 4096
PREFIX = "ChargeGuard."
DEFAULTS = {
    "appearance": {"menuBar": {"mode": "fixed", "colored": False, "powerIndicator": True},
                   "hideMenuBar": False},
    "policyPreview": {"previewEnabled": False, "lower": 25, "upper": 80,
                      "dischargeAboveLimit": False, "inhibitBeforeSleep": False,
                      "thermalEnabled": False, "maximumCelsius": 40,
                      "hysteresisCelsius": 3, "cooldownSeconds": 120},
    "notificationPreview": {"enabled": False, "thermalReminders": True, "batteryReminders": True},
    "magSafePreview": {"greenAtOrAboveLimit": False},
    "general": {"language": "system", "introductionRead": False},
}
KEYS = {PREFIX + name + ".v1": name for name in DEFAULTS}


def canonical(record):
    return json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False,
                      allow_nan=False).encode("utf-8")


def same_shape(value, template):
    if isinstance(template, dict):
        return (type(value) is dict and set(value) == set(template)
                and all(same_shape(value[k], template[k]) for k in template))
    return type(value) is type(template)


def valid_values(name, value):
    if not same_shape(value, DEFAULTS[name]):
        return False
    if name == "appearance":
        return value["menuBar"]["mode"] in ("fixed", "dynamic", "percentage", "remainingTime")
    if name == "general":
        return value["language"] in ("system", "traditional", "simplified", "english")
    if name == "policyPreview":
        return (10 <= value["lower"] <= 90 and 15 <= value["upper"] <= 100
                and value["lower"] < value["upper"] and 30 <= value["maximumCelsius"] <= 50
                and 2 <= value["hysteresisCelsius"] <= 10 and 30 <= value["cooldownSeconds"] <= 600)
    return True


def inspect_record(name, raw):
    if type(raw) is not bytes or not 0 < len(raw) <= MAX_RECORD:
        return "invalidOrOversized", None
    try:
        record = e.parse_inventory(raw)
        if type(record.get("schemaVersion")) is not int:
            return "invalidOrOversized", None
        if record["schemaVersion"] != 1:
            return "unsupportedVersion", None
        if (set(record) != {"schemaVersion", "preferences"}
                or not valid_values(name, record["preferences"])
                or canonical(record) != raw):
            return "invalidOrOversized", None
        return "validatedV1", record["preferences"]
    except (Error, ValueError, TypeError, KeyError, UnicodeError, OverflowError, RecursionError):
        return "invalidOrOversized", None


def safe_recovery(name, value):
    proposed = copy.deepcopy(value if value is not None else DEFAULTS[name])
    # Restore display choices and numeric thresholds only as a worksheet.
    # Deliberately require new opt-in for each preview and onboarding.
    if name == "appearance":
        proposed["hideMenuBar"] = False
    elif name == "policyPreview":
        for key in ("previewEnabled", "dischargeAboveLimit", "inhibitBeforeSleep", "thermalEnabled"):
            proposed[key] = False
    elif name == "notificationPreview":
        proposed["enabled"] = False
    elif name == "magSafePreview":
        proposed["greenAtOrAboveLimit"] = False
    elif name == "general":
        proposed["introductionRead"] = False
    return proposed


def review(raw, declared_domain):
    require(declared_domain == DOMAIN, "Only development preference domain is supported")
    require(0 < len(raw) <= MAX_PLIST, "Preference export outside size limit")
    try:
        values = plistlib.loads(raw)
    except (ValueError, TypeError, OverflowError, RecursionError, plistlib.InvalidFileException) as exc:
        raise Error("Invalid preference plist") from exc
    require(type(values) is dict and len(values) <= 1024, "Unexpected preference root")
    # An unrelated or empty export cannot establish domain identity. Permit
    # empty dictionaries for fresh installations; never infer authenticity.
    groups = []
    for key, name in KEYS.items():
        state, value = inspect_record(name, values[key]) if key in values else ("absent", None)
        groups.append({"key": key, "state": state, "validatedBackup": value,
                       "suggestedManualRecovery": safe_recovery(name, value),
                       "preserveOriginalForReview": state in ("invalidOrOversized", "unsupportedVersion")})
    return {
        "schemaVersion": 1, "revision": REVISION, "declaredDomain": DOMAIN,
        "inputSHA256": hashlib.sha256(raw).hexdigest(),
        "domainAuthenticityVerified": False,
        "groups": groups, "ignoredFieldCount": sum(k not in KEYS for k in values),
        "unknownChargeGuardFieldCount": sum(k.startswith(PREFIX) and k not in KEYS for k in values),
        "mode": "manualRecoveryWorksheet", "qualification": "pendingOperatorReview",
        "automaticMigrationAvailable": False, "preferencesModified": False,
        "filesDeleted": False, "systemSettingsModified": False,
        "hardwareRestorationVerified": False, "executionAuthorized": False,
        "releaseAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preferences-plist", type=Path, required=True)
    parser.add_argument("--declared-domain", required=True)
    args = parser.parse_args()
    try:
        with args.preferences_plist.open("rb") as f:
            raw = f.read(MAX_PLIST + 1)
        print(json.dumps(review(raw, args.declared_domain), indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (Error, OSError, ValueError, TypeError, OverflowError, RecursionError) as exc:
        print("Development recovery review failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
