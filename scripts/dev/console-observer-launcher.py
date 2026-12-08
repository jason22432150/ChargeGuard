"""Development-only OFFLINE launcher fixture; no live observer entry point.

Use only the freshly compiled, reviewed probe supplied by XCTest. No real
account input, shell execution, files containing UID mappings, or services.
"""
import errno
import fcntl
import json
import math
import os
import select
import signal
import sys
import threading
import time
import uuid


def endpoint(fd):
    """Move endpoints above the fixed child descriptors; caller owns fd."""
    try:
        return fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, 10)
    finally:
        os.close(fd)


def high_pipe():
    r, w = os.pipe()
    try:
        rr = endpoint(r)
    except BaseException:
        os.close(w)
        raise
    try:
        return rr, endpoint(w)
    except BaseException:
        os.close(rr)
        raise


def close_fd(fd):
    try:
        os.close(fd)
    except OSError as exc:
        if exc.errno != errno.EBADF:
            raise


def inherited_close_actions(owned):
    """Snapshot inheritable fds in this single-threaded offline launcher.

    The caller creates all endpoints before this snapshot and does not
    open further fds before spawn. Not a concurrent-process allowlist.
    """
    if threading.active_count() != 1:
        raise RuntimeError("concurrent fixture launcher rejected")
    actions = []
    for name in os.listdir("/dev/fd"):
        if not name.isascii() or not name.isdecimal():
            continue
        fd = int(name)
        if fd <= 3 or fd in owned:
            continue
        try:
            inheritable = os.get_inheritable(fd)
        except OSError as exc:
            if exc.errno == errno.EBADF:
                # Directory enumeration may include its own now-closed fd.
                continue
            raise
        if inheritable:
            actions.append((os.POSIX_SPAWN_CLOSE, fd))
    return actions


def wait_nonblocking(pid):
    # ChildProcessError means ownership is lost: propagate, never signal.
    child, status = os.waitpid(pid, os.WNOHANG)
    return status if child == pid else None


def terminate_owned(pid):
    """Only our unreaped direct child; never a group or an arbitrary PID."""
    status = wait_nonblocking(pid)
    if status is not None:
        return status
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            pass
        deadline = time.monotonic() + 0.5
        while time.monotonic() < deadline:
            status = wait_nonblocking(pid)
            if status is not None:
                return status
            time.sleep(0.01)
    # Do not claim cleanup or block indefinitely if the kernel cannot reap.
    raise RuntimeError("fixture child not reaped")


def supervise(executable, args, mapping, timeout=3.0, cap=4096):
    """Bound capture and supervise one offline child.

    This is not a production sandbox or a hard real-time deadline.
    No captured bytes are printed by this function.
    """
    if not (0 < timeout <= 5 and 0 < cap <= 4096 and len(mapping) <= 22):
        raise ValueError("invalid fixture bounds")
    fds = set()
    pid = None
    reaped = False
    try:
        mr, mw = high_pipe()
        fds.update((mr, mw))
        out, ow = high_pipe()
        fds.update((out, ow))
        # Small bounded payload fits an empty pipe; write before spawning.
        if os.write(mw, mapping) != len(mapping):
            raise RuntimeError("fixture mapping write incomplete")
        close_fd(mw)
        fds.remove(mw)
        actions = [
            (os.POSIX_SPAWN_DUP2, mr, 3),
            (os.POSIX_SPAWN_DUP2, ow, 1),
            (os.POSIX_SPAWN_DUP2, ow, 2),
            (os.POSIX_SPAWN_OPEN, 0, "/dev/null", os.O_RDONLY, 0),
            *[(os.POSIX_SPAWN_CLOSE, fd) for fd in (mr, out, ow)],
        ]
        # Refuse a failed descriptor snapshot rather than spawning with
        # unknown inheritance. Reserved fds 0..3 are replaced above.
        actions.extend(inherited_close_actions(fds))
        pid = os.posix_spawn(executable, [executable, *args],
                             {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
                             file_actions=actions,
                             setsigmask=(), setsigdef=(signal.SIGINT, signal.SIGTERM, signal.SIGPIPE))
        for fd in (mr, ow):
            close_fd(fd)
            fds.remove(fd)
        os.set_blocking(out, False)
        deadline = time.monotonic() + timeout
        data = bytearray()
        status = None
        eof = False
        reason = "exited"
        while True:
            if status is None:
                status = wait_nonblocking(pid)
                reaped = status is not None
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                reason = "timeout"
                break
            if eof and reaped:
                break
            if eof:
                time.sleep(min(0.01, remaining))
                continue
            ready, _, _ = select.select([out], [], [], min(0.05, remaining))
            if not ready:
                continue
            try:
                chunk = os.read(out, min(1024, cap + 1 - len(data)))
            except BlockingIOError:
                continue
            if not chunk:
                eof = True
                continue
            if len(data) + len(chunk) > cap:
                reason = "outputLimit"
                break
            data.extend(chunk)
        if not reaped:
            status = terminate_owned(pid)
            reaped = True
        return reason, status, bytes(data)
    finally:
        try:
            if pid is not None and not reaped:
                terminate_owned(pid)
        finally:
            for fd in fds:
                close_fd(fd)


def normal_exit(result, code, expected):
    reason, status, data = result
    return (reason == "exited" and os.WIFEXITED(status)
            and os.WEXITSTATUS(status) == code and data == expected)


# Wire-format validation only. A candidate is NOT authenticated evidence,
# proof of complete notifications, or an authorization decision.
MAX_TRACE_BYTES = 512 * 1024
MAX_TRACE_ROWS = 1024
MAX_LINE_BYTES = 1024
BASE_KEYS = {"run", "scenario", "instance", "sequence", "elapsed",
             "event", "status", "truncated"}


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate field")
        result[key] = value
    return result


def reject_constant(_):
    raise ValueError("nonfinite number")


def canonical_uuid(value):
    if type(value) is not str or len(value) != 36:
        raise ValueError("invalid identifier")
    parsed = uuid.UUID(value)
    if value.lower() != str(parsed):
        raise ValueError("invalid identifier")
    return parsed


def trace_candidate(result, expected_run, expected_scenario, seconds):
    """Return only a boolean; never echo untrusted rows or identifiers.

    Accept the complete durationReached subset of the Swift schema.
    Cancelled, interrupted, failed or truncated runs are not candidates.
    The caller must independently verify environment, binary, operator
    ground truth and scope. No real-account launcher exists here.
    """
    try:
        reason, status, data = result
        if (reason != "exited" or type(status) is not int
                or not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0
                or type(data) is not bytes or not 0 < len(data) <= MAX_TRACE_BYTES
                or not data.endswith(b"\n") or type(seconds) is not int
                or not 1 <= seconds <= 120
                or expected_scenario not in {"GUI-%02d" % n for n in range(1, 11)}):
            return False
        expected = canonical_uuid(expected_run)
        lines = data[:-1].split(b"\n")
        if not 5 <= len(lines) <= MAX_TRACE_ROWS or (len(lines) - 5) % 3:
            return False
        instance = None
        previous = 0.0
        generation = 1
        for index, line in enumerate(lines):
            if not 0 < len(line) <= MAX_LINE_BYTES:
                return False
            row = json.loads(line.decode("utf-8", errors="strict"),
                             object_pairs_hook=unique_object,
                             parse_constant=reject_constant)
            if type(row) is not dict:
                return False
            if index == 0:
                event = "start"
            elif index == 1:
                event = "subscriptionReady"
            elif index == len(lines) - 2:
                event = "stop"
            elif index == len(lines) - 1:
                event = "cleanup"
            elif index == 2:
                event = "snapshot"
            else:
                event = ("hint", "invalidation", "snapshot")[(index - 3) % 3]
            terminal = event in ("stop", "cleanup")
            keys = BASE_KEYS | (set() if terminal else {"generation"})
            if event == "snapshot":
                keys = keys | {"console"}
            if set(row) != keys:
                return False
            current_instance = canonical_uuid(row["instance"])
            if instance is None:
                instance = current_instance
            if (canonical_uuid(row["run"]) != expected
                    or current_instance != instance
                    or row["scenario"] != expected_scenario
                    or type(row["sequence"]) is not int
                    or row["sequence"] != index + 1
                    or row["truncated"] is not False
                    or row["event"] != event):
                return False
            elapsed = row["elapsed"]
            if (type(elapsed) not in (int, float) or not math.isfinite(elapsed)
                    or elapsed < previous
                    or (not terminal and elapsed >= seconds)
                    or (terminal and elapsed < seconds)):
                return False
            previous = elapsed
            if event == "hint":
                generation += 1
            if not terminal and (type(row["generation"]) is not int
                                 or row["generation"] != generation):
                return False
            if event == "snapshot":
                alias = row["console"]
                if alias not in ("A", "B", "other", "unknown"):
                    return False
                if row["status"] != ("unknown" if alias == "unknown" else "observed"):
                    return False
            elif row["status"] != ("durationReached" if event == "stop" else "ok"):
                return False
        return True
    except (ValueError, TypeError, KeyError, OverflowError, RecursionError):
        return False


def trace_self_test(probe):
    # The positive wire fixture is emitted by the actual Swift encoder.
    run = "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4"
    result = supervise(probe, ["--trace-self-test"], b"")
    if not trace_candidate(result, run, "GUI-01", 1):
        return False
    reason, status, data = result
    rows = [json.loads(line) for line in data.splitlines()]

    def check(raw, valid=False, why=reason, code=status):
        return trace_candidate((why, code, raw), run, "GUI-01", 1) == valid

    def encode(records):
        return b"".join(json.dumps(row, separators=(",", ":")).encode() + b"\n"
                        for row in records)

    def changed(index, **fields):
        copy = [dict(row) for row in rows]
        copy[index].update(fields)
        return encode(copy)

    if not all(check(raw) for raw in (
        data[:-1], data + b"\n", b"", b"x" * (MAX_TRACE_BYTES + 1),
        b" " * MAX_LINE_BYTES + data,
        b'{"run":"x","run":"y"}\n' + b"\n".join(data.splitlines()[1:]) + b"\n",
        data.replace(b'"sequence":1', b'"sequence":1,"sequence":1', 1),
        changed(0, sequence=True), changed(1, sequence=1),
        changed(2, uid=12345), changed(2, console="private-user"),
        changed(2, status="unknown"), changed(3, generation=1),
        changed(4, elapsed=0), changed(2, elapsed=float("nan")),
        changed(2, elapsed=float("inf")), changed(2, elapsed=True),
        changed(3, instance="aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa"),
        changed(1, run="aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa"),
        changed(2, scenario="GUI-02"), changed(2, truncated=True),
        changed(-2, status="cancelled"), changed(-2, elapsed=0.9),
        changed(-1, status="failed"), changed(-1, generation=2),
        encode(rows[:-1]), encode(rows[:3] + rows[4:]),
        encode(rows[:3] + [rows[4], rows[3]] + rows[5:]),
        data.replace(b'"console":"A"', b'"console":"\xff"', 1),
    )):
        return False
    if not check(changed(2, console="unknown", status="unknown"), valid=True):
        return False
    if not check(data, why="timeout") or not check(data, why="outputLimit"):
        return False
    if not check(data, code=1 << 8) or not check(data, code=signal.SIGTERM):
        return False
    if trace_candidate(result, run, "GUI-02", 1) or trace_candidate(result, run, "GUI-01", 2):
        return False
    return True


def self_test(probe):
    if not trace_self_test(probe):
        return False
    if not normal_exit(supervise(probe, ["--mapping-self-test"], b"12345 12346\n"),
                       0, b"mapping fixture ok\n"):
        return False
    if not normal_exit(supervise(probe, ["--mapping-self-test"], b"1 2\n"),
                       2, b"mapping fixture rejected\n"):
        return False
    # Real child exit, actual output cap and timeout; no native subscription.
    py = os.path.abspath(sys.executable)
    script = os.path.abspath(__file__)
    blocked = supervise(py, [script, "--fixture-sleep"], b"", timeout=0.2)
    if blocked[0] != "timeout" or not os.WIFSIGNALED(blocked[1]):
        return False
    overflow = supervise(py, [script, "--fixture-output"], b"", cap=64)
    if overflow[0] != "outputLimit" or len(overflow[2]) > 64:
        return False
    if not normal_exit(supervise(py, [script, "--fixture-exact"], b"", cap=64),
                       0, b"x" * 64):
        return False
    # An intentionally inheritable high fd must not reach the child.
    # No real file or account data is placed in this synthetic pipe.
    sentinel_r, sentinel_w = high_pipe()
    sentinel = None
    try:
        sentinel = fcntl.fcntl(sentinel_r, fcntl.F_DUPFD, 100)
        os.set_inheritable(sentinel, True)
        isolated = supervise(py, [script, "--fixture-fd", str(sentinel)], b"")
        if not normal_exit(isolated, 0, b"fd isolated\n"):
            return False
        # Spawn actions must not close or alter the parent's sentinel.
        if not os.get_inheritable(sentinel):
            return False
        os.fstat(sentinel)
    finally:
        if sentinel is not None:
            close_fd(sentinel)
        close_fd(sentinel_r)
        close_fd(sentinel_w)
    # The child announces that SIGTERM is ignored before stalling.
    # Timeout is not successful evidence; require actual SIGKILL/reap.
    stubborn = supervise(py, [script, "--fixture-ignore-term"], b"", timeout=2.0)
    if (stubborn[0] != "timeout" or stubborn[2] != b"ready\n"
            or not os.WIFSIGNALED(stubborn[1])
            or os.WTERMSIG(stubborn[1]) != signal.SIGKILL):
        return False
    return True


def main():
    args = sys.argv[1:]
    if args == ["--fixture-sleep"]:
        time.sleep(10)
        return 1
    if args == ["--fixture-output"]:
        os.write(1, b"x" * 4096)
        time.sleep(10)
        return 1
    if args == ["--fixture-exact"]:
        os.write(1, b"x" * 64)
        return 0
    if args == ["--fixture-ignore-term"]:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        os.write(1, b"ready\n")
        time.sleep(10)
        return 1
    if len(args) == 2 and args[0] == "--fixture-fd":
        try:
            os.fstat(int(args[1]))
        except OSError as exc:
            if exc.errno == errno.EBADF:
                os.write(1, b"fd isolated\n")
                return 0
        return 1
    if (len(args) != 2 or args[0] != "--self-test"
            or os.getuid() == 0 or os.getuid() != os.geteuid()):
        print("offline launcher fixture rejected", file=sys.stderr)
        return 2
    try:
        ok = self_test(os.path.abspath(args[1]))
    except Exception:
        # No paths, input payload or child output in public diagnostics.
        ok = False
    print("launcher self-test ok" if ok else "launcher self-test failed")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
