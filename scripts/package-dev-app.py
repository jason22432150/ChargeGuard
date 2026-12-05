#!/usr/bin/env python3
"""Pinned local development bundle. No installation, distribution or signing."""
import argparse
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path, PurePosixPath
import platform
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile

spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("collect-readonly-evidence.py"))
evidence = importlib.util.module_from_spec(spec)
spec.loader.exec_module(evidence)
require = evidence.require
Error = evidence.EvidenceError
REVISION = "CG-P07-002-v1"
APP = "ChargeGuard.app"
EXEC = APP + "/Contents/MacOS/chargeguard-app"
PLIST = APP + "/Contents/Info.plist"
FILES = {EXEC: 0o755, PLIST: 0o644}
DIRS = {APP, APP + "/Contents", APP + "/Contents/MacOS"}
FLAGS = ("physicalControlAvailable", "monitoringConnected", "notificationDeliveryAvailable",
         "nativeLEDControlAvailable", "helperInstallationAvailable", "executionAuthorized")
MAX_FILE = 128 * 1024 * 1024


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value) is not None


def regular(path, mode, maximum=MAX_FILE):
    s = path.lstat()
    require(stat.S_ISREG(s.st_mode) and s.st_nlink == 1 and
            stat.S_IMODE(s.st_mode) == mode and 0 < s.st_size <= maximum,
            "Unexpected file type, permissions or size: " + path.name)
    return s


def validate_plist(path):
    regular(path, 0o644, 65536)
    info = plistlib.loads(path.read_bytes())
    for k, v in {"CFBundleIdentifier": "org.chargeguard.development",
                 "CFBundleExecutable": "chargeguard-app", "CFBundlePackageType": "APPL",
                 "LSMinimumSystemVersion": "13.0", "CFBundleShortVersionString": "0.1.0",
                 "CFBundleVersion": "1"}.items():
        require(info.get(k) == v, "Unexpected bundle metadata: " + k)
    require(info.get("LSUIElement") is True, "Expected agent bundle")
    return info


def validate_self_check(report):
    require(type(report.get("schemaVersion")) is int and report["schemaVersion"] == 1,
            "Unknown self-check schema")
    require(report.get("bundleIdentifier") == "org.chargeguard.development" and
            report.get("agentBundle") is True and report.get("monitoringImplemented") is True,
            "Unexpected app identity")
    require(all(report.get(k) is False for k in FLAGS), "Unexpected app authority")
    require(all(report.get(k) is True for k in ("policySimulationOnly",
            "notificationSimulationOnly", "magSafeSimulationOnly")), "Expected simulation-only features")
    require(report.get("supportedInterfaceLanguages") == ["zh-Hant", "zh-Hans", "en"] or
            (isinstance(report.get("supportedInterfaceLanguages"), list) and
             sorted(report["supportedInterfaceLanguages"]) == ["en", "zh-Hans", "zh-Hant"]),
            "Unexpected language catalog")
    return {k: report[k] for k in FLAGS}


def inventory(root):
    require(stat.S_ISDIR(root.lstat().st_mode), "Expected real package directory")
    require({p.name for p in root.iterdir()} == {APP, "manifest.json"}, "Unexpected package entries")
    for relative in sorted(DIRS):
        path = root / relative
        require(stat.S_ISDIR(path.lstat().st_mode), "Unexpected bundle directory")
        expected = {PurePosixPath(p).name for p in DIRS | set(FILES)
                    if str(PurePosixPath(p).parent) == relative}
        require({p.name for p in path.iterdir()} == expected, "Unexpected bundle entries")
    result = {}
    for relative, mode in sorted(FILES.items()):
        path = root / relative
        s = regular(path, mode)
        result[relative] = {"sha256": digest(path), "bytes": s.st_size, "mode": format(mode, "04o")}
    validate_plist(root / PLIST)
    return result


def verify(root, expected):
    require(sha(expected), "Expected full Git SHA")
    require(stat.S_ISDIR(root.lstat().st_mode), "Expected real package directory")
    manifest_path = root / "manifest.json"
    regular(manifest_path, 0o600, 65536)
    m = evidence.parse_inventory(manifest_path.read_bytes())
    require(type(m.get("schemaVersion")) is int and m["schemaVersion"] == 1
            and m.get("revision") == REVISION and m.get("sourceCommit") == expected
            and sha(m.get("sourceTree")), "Unexpected manifest identity")
    require(m.get("architecture") in ("arm64", "x86_64") and
            m.get("buildConfiguration") == "release" and
            m.get("buildTargetMinimumMacOS") == "13.0", "Unexpected build configuration")
    require(m.get("developmentOnly") is True and m.get("sourceArchiveBuild") is True and
            m.get("distributionSigned") is False and m.get("notarized") is False and
            m.get("guiAcceptancePerformed") is False and m.get("physicalMachineVerified") is False,
            "Unexpected qualification claim")
    flags = m.get("headlessSelfCheck")
    require(isinstance(flags, dict) and set(flags) == set(FLAGS)
            and all(flags[k] is False for k in FLAGS), "Unexpected authority claims")
    require(m.get("files") == inventory(root), "Bundle integrity mismatch")
    return m


def extract_source(root, expected, destination):
    # Git archive reads committed objects, not ignored/untracked local files.
    # Reject symlinks, special files and path traversal. No external packages.
    try:
        result = subprocess.run(["git", "archive", "--format=tar", expected], cwd=root,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=30, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Error("Git archive failed") from exc
    require(result.returncode == 0 and len(result.stdout) <= 32 * 1024 * 1024,
            "Git archive failed or too large")
    with tarfile.open(fileobj=io.BytesIO(result.stdout), mode="r:") as tar:
        seen = set()
        total = 0
        for member in tar:
            path = PurePosixPath(member.name)
            require(not path.is_absolute() and path.parts and ".." not in path.parts
                    and path not in seen and (member.isdir() or member.isfile()),
                    "Unexpected archive member")
            seen.add(path)
            target = destination.joinpath(*path.parts)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                total += member.size
                require(total <= 32 * 1024 * 1024, "Source archive exceeds limit")
                target.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(member) as source, target.open("xb") as output:
                    shutil.copyfileobj(source, output)
                target.chmod(0o644)
    require((destination / "Package.swift").is_file(), "Missing committed package")


def build(root, expected):
    require(sys.platform == "darwin" and os.geteuid() != 0, "Use macOS as a normal user")
    require(sha(expected), "Expected full Git SHA")
    evidence.check_source(root, expected)
    tree = evidence.run(root, ["git", "rev-parse", expected + "^{tree}"], 10).decode("ascii").strip()
    require(sha(tree), "Invalid source tree")
    arch = platform.machine()
    require(arch in ("arm64", "x86_64"), "Unsupported process architecture")
    swift = evidence.run(root, ["swift", "--version"], 30).decode("utf-8").splitlines()[0]
    require("Swift version" in swift and len(swift) <= 256, "Unknown Swift toolchain")
    sdk = evidence.run(root, ["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-version"], 30).decode("ascii").strip()
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", sdk), "Unknown SDK version")
    out = None
    try:
        with tempfile.TemporaryDirectory(prefix="chargeguard-package-") as temp:
            work = Path(temp)
            source, scratch = work / "source", work / "scratch"
            source.mkdir()
            extract_source(root, expected, source)
            # Only local native-architecture product; no universal binary claim.
            args = ["swift", "build", "--scratch-path", str(scratch), "-c", "release"]
            evidence.run(source, args + ["--product", "chargeguard-app"], 300)
            bin_path = Path(evidence.run(source, args + ["--show-bin-path"], 30)
                            .decode("utf-8").strip()).resolve()
            binary = (bin_path / "chargeguard-app").resolve()
            require(scratch.resolve() in binary.parents and binary.is_file(), "Unexpected executable path")
            actual = evidence.run(source, ["/usr/bin/lipo", "-archs", str(binary)], 15).decode("ascii").split()
            require(actual == [arch], "Executable architecture differs from build process")
            evidence.check_source(root, expected)
            # Use a private, unique sibling output, not a system install directory.
            output_base = root / ".build"
            output_base.mkdir(exist_ok=True)
            require(stat.S_ISDIR(output_base.lstat().st_mode), "Unsafe output directory")
            out = Path(tempfile.mkdtemp(prefix="ChargeGuard-package.", dir=output_base))
            executable = out / EXEC
            executable.parent.mkdir(parents=True)
            shutil.copyfile(binary, executable)
            executable.chmod(0o755)
            shutil.copyfile(source / "AppBundle/Info.plist", out / PLIST)
            (out / PLIST).chmod(0o644)
            validate_plist(out / PLIST)
            # Execute only the just-built binary in its headless branch.
            report = evidence.parse_inventory(evidence.run(source, [str(executable), "--self-check"], 30))
            flags = validate_self_check(report)
            manifest_path = out / "manifest.json"
            manifest_path.touch(mode=0o600, exist_ok=False)
            manifest = {
                "schemaVersion": 1, "revision": REVISION, "sourceCommit": expected,
                "sourceTree": tree, "architecture": arch, "swiftVersion": swift,
                "macOSSDKVersion": sdk, "buildConfiguration": "release",
                "buildTargetMinimumMacOS": "13.0", "sourceArchiveBuild": True,
                "developmentOnly": True, "distributionSigned": False, "notarized": False,
                "guiAcceptancePerformed": False, "physicalMachineVerified": False,
                "headlessSelfCheck": flags, "files": inventory(out),
            }
            manifest_path.write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n", encoding="utf-8")
            verify(out, expected)
            evidence.check_source(root, expected)
        return out
    except BaseException:
        if out is not None:
            shutil.rmtree(out)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected-commit", required=True)
    parser.add_argument("--verify", type=Path, help="Verify existing package without running executable")
    args = parser.parse_args()
    try:
        if args.verify is not None:
            verify(args.verify, args.expected_commit)
            print("Development package integrity matches manifest; not authenticated.")
        else:
            print(build(Path(__file__).resolve().parents[1], args.expected_commit))
        return 0
    except (Error, OSError, UnicodeError, ValueError, TypeError, IndexError, tarfile.TarError) as exc:
        print("Development packaging failed: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
