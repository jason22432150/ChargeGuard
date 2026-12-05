#!/usr/bin/env python3
"""Measure a newly built read-only CLI child; no GUI launch or power changes."""
import argparse
import importlib.util
import json
import math
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def module(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


packager = module("packager", "package-dev-app.py")
monitor = module("monitor", "monitor-acceptance.py")
require, Error = packager.require, packager.Error
REVISION = "CG-P07-005-v1"
MAX_DURATION = 3600
MAX_SAMPLES = 1801


def validate_options(duration, interval):
    require(type(duration) is int and 5 <= duration <= MAX_DURATION, "Duration must be 5–3600 seconds")
    require(type(interval) is int and 1 <= interval <= 60, "Interval must be 1–60 seconds")
    # Count budget also accommodates early power events; those may end a run earlier.
    require(duration <= interval * (monitor.MAX_ROWS - 1), "Duration exceeds periodic event budget")


def finite(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def summarize(trace, expected, duration, interval, elapsed, user_cpu, system_cpu,
              peak_bytes, samples, completion):
    validate_options(duration, interval)
    require(finite(elapsed) and elapsed > 0 and finite(user_cpu) and finite(system_cpu),
            "Invalid process timing")
    require(type(peak_bytes) is int and peak_bytes > 0, "Invalid peak RSS")
    require(completion in ("durationReached", "eventLimitReached"), "Unexpected termination")
    require(isinstance(samples, list) and len(samples) <= MAX_SAMPLES, "Too many RSS samples")
    last = -1
    rss = []
    for at, kib in samples:
        require(finite(at) and last <= at <= elapsed and type(kib) is int and kib > 0,
                "Invalid RSS sample")
        last = at
        rss.append(kib)
    # The dynamically loaded monitor and packager each load evidence.py
    # independently; their EvidenceError classes have different identities.
    # Translate only the expected validation exception at this boundary.
    try:
        report = monitor.validate(trace, expected)
    except monitor.Error as exc:
        raise Error("Monitor trace rejected: " + str(exc)) from exc
    require(completion != "eventLimitReached" or report["rows"] == monitor.MAX_ROWS,
            "Child exited before requested observation completed")
    require(completion != "durationReached" or elapsed >= duration, "Duration not reached")
    # Report only observations, not guessed counts of physical sensor operations.
    reads = report["rows"] - report["eventCounts"]["sleep"]
    cpu = user_cpu + system_cpu
    return {
        "schemaVersion": 1, "revision": REVISION, "sourceCommit": expected,
        "measurementTarget": "readOnlyCLI", "buildConfiguration": "release",
        "requestedDurationSeconds": duration, "reconciliationIntervalSeconds": interval,
        "elapsedMonotonicSeconds": round(elapsed, 6), "completionReason": completion,
        "userCPUSeconds": round(user_cpu, 6), "systemCPUSeconds": round(system_cpu, 6),
        "meanCPUPercentOfOneCore": round(cpu / elapsed * 100, 6),
        "peakResidentBytes": peak_bytes, "rssSamples": len(rss),
        "firstSampleRSSKiB": rss[0] if rss else None,
        "lastSampleRSSKiB": rss[-1] if rss else None,
        "sampledRSSChangeKiB": rss[-1] - rss[0] if len(rss) >= 2 else None,
        "maxSampledRSSKiB": max(rss) if rss else None,
        "monitorEvents": report["eventCounts"], "acquisitionWindowsObserved": reads,
        "acquisitionWindowsPerMinute": round(reads / elapsed * 60, 6),
        "traceSHA256": report["traceSHA256"], "childExitedNormally": True,
        "qualification": "pendingOperatorReview", "guiMeasured": False,
        "energyMeasured": False, "physicalMachineVerified": False,
        "executionAuthorized": False,
    }


def sample_rss(pid):
    # PID is exclusively the unreaped child we launched, never user supplied.
    result = subprocess.run(["/bin/ps", "-o", "rss=", "-p", str(pid)],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=2, check=False)
    if result.returncode != 0 or not result.stdout.strip():
        return None
    value = int(result.stdout.strip())
    return value if value > 0 else None


def measure(cli, expected, duration, interval):
    validate_options(duration, interval)
    # wait4 provides per-child CPU and peak RSS, excluding ps and Python.
    # Darwin ru_maxrss is bytes. Linux has different units; reject elsewhere.
    require(sys.platform == "darwin" and os.geteuid() != 0, "Use macOS as a normal user")
    samples = []
    with tempfile.TemporaryFile() as output:
        started = time.monotonic()
        child = subprocess.Popen([str(cli), "--watch", "--thermal", "--interval", str(interval),
                                  "--count", str(monitor.MAX_ROWS)],
                                 stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.DEVNULL)
        deadline = started + duration
        next_sample = started
        stop_deadline = None
        completion = "eventLimitReached"
        try:
            while True:
                pid, status, usage = os.wait4(child.pid, os.WNOHANG)
                if pid:
                    child.returncode = os.waitstatus_to_exitcode(status)
                    ended = time.monotonic()
                    break
                now = time.monotonic()
                require(os.fstat(output.fileno()).st_size <= monitor.MAX_BYTES, "Trace exceeded limit")
                if now >= deadline and stop_deadline is None:
                    # Only signal the unreaped owned child. No sleep prevention.
                    os.kill(child.pid, signal.SIGTERM)
                    completion = "durationReached"
                    stop_deadline = now + 5
                if stop_deadline is not None:
                    require(now < stop_deadline, "CLI failed to stop within grace period")
                elif now >= next_sample:
                    rss = sample_rss(child.pid)
                    if rss is not None:
                        samples.append((time.monotonic() - started, rss))
                        require(len(samples) <= MAX_SAMPLES, "RSS sample limit exceeded")
                    next_sample = time.monotonic() + 2
                time.sleep(0.2)
            require(child.returncode == 0, "CLI exited unsuccessfully")
            output.seek(0)
            trace = output.read(monitor.MAX_BYTES + 1)
            return summarize(trace, expected, duration, interval, ended - started,
                             usage.ru_utime, usage.ru_stime, int(usage.ru_maxrss), samples, completion)
        finally:
            if child.returncode is None:
                # Exception, interrupt or timeout: terminate only owned child and reap.
                try:
                    os.kill(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                _, status, _ = os.wait4(child.pid, 0)
                child.returncode = os.waitstatus_to_exitcode(status)


def collect(root, expected, duration, interval):
    require(sys.platform == "darwin" and os.geteuid() != 0, "Use macOS as a normal user")
    require(packager.sha(expected), "Expected full reviewed commit SHA")
    validate_options(duration, interval)
    packager.evidence.check_source(root, expected)
    with tempfile.TemporaryDirectory(prefix="chargeguard-performance-") as tmp:
        work = Path(tmp)
        source, scratch = work / "source", work / "scratch"
        source.mkdir()
        packager.extract_source(root, expected, source)
        args = ["swift", "build", "--scratch-path", str(scratch), "-c", "release"]
        packager.evidence.run(source, args + ["--product", "chargeguard-cli"], 300)
        bin_path = Path(packager.evidence.run(source, args + ["--show-bin-path"], 30)
                        .decode("utf-8").strip()).resolve()
        cli = (bin_path / "chargeguard-cli").resolve()
        require(scratch.resolve() in cli.parents and cli.is_file(), "Unexpected executable path")
        sha = packager.digest(cli)
        report = measure(cli, expected, duration, interval)
        require(packager.digest(cli) == sha, "Executable changed during measurement")
        report["executableSHA256"] = sha
    packager.evidence.check_source(root, expected)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected-commit", required=True)
    parser.add_argument("--duration", type=int, default=900)
    parser.add_argument("--interval", type=int, default=30)
    args = parser.parse_args()
    try:
        report = collect(Path(__file__).resolve().parents[1], args.expected_commit,
                         args.duration, args.interval)
        print(json.dumps(report, indent=2, sort_keys=True, allow_nan=False))
        return 0
    except (Error, OSError, ValueError, TypeError, KeyError, AttributeError,
            OverflowError, subprocess.TimeoutExpired) as exc:
        print("Performance collection failed: " + str(exc), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Performance collection interrupted; no completed report.", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
