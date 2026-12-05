#!/usr/bin/env python3
"""Read-only inspection of a verified development package, not release approval."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

spec = importlib.util.spec_from_file_location("packager", Path(__file__).with_name("package-dev-app.py"))
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)
require, Error = p.require, p.Error
REVISION = "CG-P07-007-v2"
PLIST_KEYS = {
    "CFBundleDevelopmentRegion", "CFBundleDisplayName", "CFBundleExecutable",
    "CFBundleIdentifier", "CFBundleInfoDictionaryVersion", "CFBundleName",
    "CFBundlePackageType", "CFBundleShortVersionString", "CFBundleVersion",
    "LSMinimumSystemVersion", "LSUIElement", "NSHighResolutionCapable",
}
BLOCKERS = (
    "stableBundleIdentifierPending", "distributionIdentityPending",
    "distributionSignatureUnverified", "hardenedRuntimeReleaseUnverified",
    "releaseEntitlementsReviewPending", "notarizationUnverified",
    "gatekeeperAcceptancePending", "licenseDecisionPending",
    "manualAcceptancePending", "explicitReleaseApprovalRequired",
)


def validate_metadata(info):
    require(set(info) == PLIST_KEYS, "Unexpected Info.plist keys")
    for key, value in {"CFBundleDevelopmentRegion": "zh-Hant", "CFBundleDisplayName": "ChargeGuard",
                       "CFBundleName": "ChargeGuard", "CFBundleInfoDictionaryVersion": "6.0"}.items():
        require(info.get(key) == value, "Unexpected metadata: " + key)
    require(info.get("NSHighResolutionCapable") is True, "Unexpected display metadata")


def call(args):
    try:
        result = subprocess.run(args, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                check=False, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Error("Inspection command unavailable or timed out") from exc
    require(len(result.stdout) <= 262144 and len(result.stderr) <= 262144,
            "Inspection output exceeds limit")
    return result


def parse_signature(code, stderr, entitlements, verified):
    # codesign display metadata is descriptive only, not trust-chain evidence.
    description = stderr.decode("utf-8")
    if code != 0:
        require("code object is not signed at all" in description.lower()
                and not entitlements and not verified, "Signature inspection failed")
        return {"signatureObservation": "unsigned", "executableSignatureVerified": False,
                "hardenedRuntimeObserved": False, "entitlementsInspected": False,
                "entitlementCount": None}
    flags = re.findall(r"^CodeDirectory .*?flags=0x([0-9a-fA-F]+)", description, re.M)
    require(len(flags) == 1, "Missing or ambiguous CodeDirectory flags")
    bits = int(flags[0], 16)
    ad_hoc = bool(bits & 0x2)
    # Developer ID signatures are not expected in this local development pipeline.
    # Reject other signature kinds rather than imply distribution qualification.
    require(ad_hoc, "Unexpected non-ad-hoc development signature")
    if entitlements.strip():
        value = plistlib.loads(entitlements)
        require(isinstance(value, dict), "Unexpected entitlements format")
    else:
        value = {}
    require(not value, "Unexpected entitlement in development executable")
    require(verified, "Development executable signature verification failed")
    return {"signatureObservation": "adHoc", "executableSignatureVerified": True,
            "hardenedRuntimeObserved": bool(bits & 0x10000),
            "entitlementsInspected": True, "entitlementCount": 0}


def verification_diagnostic(result, path):
    # Bounded, single-line diagnostic; omit the temporary absolute path.
    message = result.stderr.decode("utf-8", errors="replace").replace(str(path), "<executable>")
    message = " ".join(message.split())[:512]
    return repr(message) if message else "no stderr"


def inspect_signature(exe, expected_digest):
    # The Swift linker can sign a standalone Mach-O before packaging. Once
    # placed under Contents/MacOS, codesign may interpret the code as a bundle
    # whose Info.plist/resources have not been sealed. Inspect a byte-identical
    # standalone copy, never re-sign or strip the original signature.
    p.regular(exe, 0o755)
    require(p.digest(exe) == expected_digest, "Executable differs from manifest")
    with tempfile.TemporaryDirectory(prefix="chargeguard-signature-audit-") as scratch:
        copy = Path(scratch) / "chargeguard-app"
        shutil.copyfile(exe, copy)
        copy.chmod(0o755)
        require(p.digest(copy) == expected_digest, "Inspection copy differs from manifest")
        displayed = call(["/usr/bin/codesign", "--display", "--verbose=4",
                          "--entitlements", "-", "--xml", str(copy)])
        verified = False
        if displayed.returncode == 0:
            result = call(["/usr/bin/codesign", "--verify", "--strict", str(copy)])
            require(result.returncode == 0,
                    "Standalone executable signature verification failed: " +
                    verification_diagnostic(result, copy))
            verified = True
        elif "code object is not signed at all" not in displayed.stderr.decode("utf-8", errors="replace").lower():
            raise Error("Signature display failed: " + verification_diagnostic(displayed, copy))
        report = parse_signature(displayed.returncode, displayed.stderr, displayed.stdout, verified)
        require(p.digest(copy) == expected_digest and p.digest(exe) == expected_digest,
                "Executable changed during inspection")
        return report


def summarize_libraries(raw):
    lines = raw.decode("utf-8").splitlines()
    require(2 <= len(lines) <= 257 and lines[0].endswith(":"), "Invalid linkage output")
    counts = dict(system=0, privateFramework=0, runtimeRelative=0, other=0)
    for line in lines[1:]:
        match = re.fullmatch(r"\s+(.+) \(compatibility version [0-9.]+, current version [0-9.]+(?:, weak)?\)", line)
        require(match is not None, "Unrecognized linkage record")
        name = match.group(1)
        if name.startswith("/System/Library/PrivateFrameworks/"):
            counts["privateFramework"] += 1
        elif name.startswith(("/System/Library/Frameworks/", "/usr/lib/")):
            counts["system"] += 1
        elif name.startswith(("@rpath/", "@loader_path/", "@executable_path/")):
            counts["runtimeRelative"] += 1
        else:
            counts["other"] += 1
    # Relative and private paths require human review; do not infer load-time
    # resolution or use of an API from a dylib install name.
    return counts


def audit(root, expected):
    require(sys.platform == "darwin" and os.geteuid() != 0, "Use macOS as a normal user")
    manifest = p.verify(root, expected)
    validate_metadata(p.validate_plist(root / p.PLIST))
    exe = root / p.EXEC
    signature = inspect_signature(exe, manifest["files"][p.EXEC]["sha256"])
    linked = call(["/usr/bin/otool", "-L", str(exe)])
    require(linked.returncode == 0, "Cannot inspect linked libraries")
    libraries = summarize_libraries(linked.stdout)
    require(p.verify(root, expected) == manifest, "Package changed during inspection")
    return {
        "schemaVersion": 1, "revision": REVISION, "sourceCommit": expected,
        "executableSHA256": manifest["files"][p.EXEC]["sha256"],
        "developmentPackageIntegrityMatched": True,
        "signatureScope": "standaloneExactByteCopy",
        "bundleSignatureVerified": False,
        "signature": signature, "linkedLibraryCounts": libraries,
        "linkageNeedsReview": any(libraries[k] for k in ("privateFramework", "runtimeRelative", "other")),
        "blockers": list(BLOCKERS), "qualification": "pendingOperatorReview",
        "distributionSigned": False, "notarized": False, "gatekeeperAccepted": False,
        "physicalMachineVerified": False, "releaseAuthorized": False,
        "executionAuthorized": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, required=True)
    parser.add_argument("--expected-commit", required=True)
    args = parser.parse_args()
    try:
        print(json.dumps(audit(args.package, args.expected_commit), indent=2, sort_keys=True))
        return 0
    except (Error, OSError, UnicodeError, ValueError, TypeError, KeyError, plistlib.InvalidFileException) as exc:
        print("Development security inspection failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
