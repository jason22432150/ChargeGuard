"""Development-only observer launcher; GUI-01 candidate requires owner approval.

The default self-test remains offline. No shell, account enumeration,
mapping files, production service or hardware operations.
"""
import errno
import fcntl
import hashlib
import json
import math
import os
import re
import select
import signal
import stat
import sys
import tempfile
import termios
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


def foreground_tty():
    try:
        return (sys.platform == "darwin" and os.getuid() != 0
                and os.getuid() == os.geteuid()
                and all(os.isatty(fd) for fd in (0, 1, 2))
                and os.tcgetpgrp(0) == os.getpgrp())
    except OSError:
        # The terminal can disappear between isatty and tcgetpgrp.
        # Reject without a traceback or local path.
        return False


def supervise(executable, args, mapping, timeout=3.0, cap=4096,
              *, live=False, cancelled=lambda: False):
    """Bound capture and supervise one owned direct child.

    Offline bounds and /dev/null remain the default. Live is a fixed
    GUI-01 scope, not a general executable interface or production sandbox.
    No captured bytes are printed by this function.
    """
    if live:
        if (not foreground_tty() or timeout != 45 or cap != MAX_TRACE_BYTES
                or len(args) != 4 or args[0] != "--observe"
                or args[2:] != ["GUI-01", "30"]
                or not valid_mapping(mapping, os.getuid())):
            raise ValueError("invalid live bounds")
        canonical_uuid(args[1])
    elif not (0 < timeout <= 5 and 0 < cap <= 4096 and len(mapping) <= 22):
        raise ValueError("invalid fixture bounds")
    deadline = time.monotonic() + timeout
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
            *[(os.POSIX_SPAWN_CLOSE, fd) for fd in (mr, out, ow)],
        ]
        if not live:
            actions.append((os.POSIX_SPAWN_OPEN, 0, "/dev/null", os.O_RDONLY, 0))
        # Live preserves foreground stdin, rejects unexpected inheritable
        # descriptors; offline exercises explicit close actions as before.
        extra = inherited_close_actions(fds)
        if live and extra:
            raise RuntimeError("unexpected descriptor inheritance")
        actions.extend(extra)
        if cancelled() or time.monotonic() >= deadline:
            raise RuntimeError("launch cancelled or expired")
        pid = os.posix_spawn(executable, [executable, *args],
                             {"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
                             file_actions=actions,
                             setsigmask=(), setsigdef=(signal.SIGINT, signal.SIGTERM, signal.SIGPIPE))
        for fd in (mr, ow):
            close_fd(fd)
            fds.remove(fd)
        os.set_blocking(out, False)
        data = bytearray()
        status = None
        eof = False
        reason = "exited"
        while True:
            if status is None:
                status = wait_nonblocking(pid)
                reaped = status is not None
            remaining = deadline - time.monotonic()
            if cancelled():
                reason = "cancelled"
                break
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


# GUI-01 preparation: only a fixed sibling executable in a private,
# owner-controlled directory. Hashes are reviewed local build values,
# not signatures; this cannot defend against a malicious same-UID actor.
def valid_mapping(mapping, owner):
    if type(mapping) is not bytes or len(mapping) > 22:
        return False
    if re.fullmatch(rb"[1-9][0-9]{0,9} [1-9][0-9]{0,9}\n", mapping) is None:
        return False
    a, b = map(int, mapping.split())
    return a == owner and 0 < a < 4294967294 and 0 < b < 4294967294 and a != b


def private_directory(path):
    info = os.lstat(path)
    return (stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o700
            and os.path.realpath(path) == path)


def reviewed_file(path, expected, executable=False):
    if re.fullmatch(r"[0-9a-f]{64}", expected) is None:
        return False
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        before = os.fstat(fd)
        if (not stat.S_ISREG(before.st_mode) or before.st_uid != os.getuid()
                or before.st_nlink != 1 or before.st_mode & 0o7022
                or not 0 < before.st_size <= 32 * 1024 * 1024
                or (executable and not before.st_mode & stat.S_IXUSR)):
            return False
        digest = hashlib.sha256()
        remaining = before.st_size
        while remaining:
            part = os.read(fd, min(65536, remaining))
            if not part:
                return False
            digest.update(part)
            remaining -= len(part)
        if os.read(fd, 1):
            return False
        after = os.fstat(fd)
        path_info = os.lstat(path)
        def identity(item):
            return (item.st_dev, item.st_ino, item.st_mode, item.st_uid,
                    item.st_nlink, item.st_size, item.st_mtime_ns, item.st_ctime_ns)
        return (identity(before) == identity(after) == identity(path_info)
                and digest.hexdigest() == expected)
    finally:
        os.close(fd)


def private_mapping(cancelled):
    """Bound noncanonical no-echo input. Never fall back to echoed input."""
    if not foreground_tty():
        return None
    original = termios.tcgetattr(0)
    hidden = termios.tcgetattr(0)
    hidden[3] &= ~(termios.ECHO | termios.ECHONL | termios.ICANON)
    hidden[6][termios.VMIN] = 0
    hidden[6][termios.VTIME] = 0
    data = bytearray()
    deadline = time.monotonic() + 30
    try:
        termios.tcsetattr(0, termios.TCSAFLUSH, hidden)
        # Confirm the kernel's effective echo/canonical settings before
        # requesting any private input. No echoed fallback is permitted.
        effective = termios.tcgetattr(0)
        if effective[3] & (termios.ECHO | termios.ECHONL | termios.ICANON):
            return None
        if cancelled() or time.monotonic() >= deadline or not foreground_tty():
            return None
        print("Enter A UID, one space, B UID, then Return (hidden, 30s).",
              file=sys.stderr, flush=True)
        while not cancelled():
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not foreground_tty():
                return None
            if not select.select([0], [], [], min(remaining, 0.1))[0]:
                continue
            part = os.read(0, 1)
            if (cancelled() or time.monotonic() >= deadline
                    or not foreground_tty() or not part or len(data) >= 22):
                return None
            data.extend(part)
            if part == b"\n":
                result = bytes(data)
                return result if valid_mapping(result, os.getuid()) and not cancelled() else None
            if part not in b"0123456789 ":
                return None
        return None
    finally:
        try:
            termios.tcsetattr(0, termios.TCSAFLUSH, original)
        finally:
            data[:] = b"\0" * len(data)
        print("", file=sys.stderr, flush=True)


def save_candidate(directory, run, data):
    """Opt-in validated redacted data only; no overwrite or auto-upload."""
    if not private_directory(directory):
        raise RuntimeError("private directory required")
    name = "gui01-" + str(canonical_uuid(run)) + ".jsonl"
    path = os.path.join(directory, name)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "wb") as output:
            output.write(data)
    except BaseException:
        # Private trusted directory; partial evidence is never success.
        os.unlink(path)
        raise
    return name


def live_gui01(args):
    # The flag records the operator's explicit attestation, NOT a security
    # credential. Do not invoke until the owner approves environment/actions.
    if (len(args) not in (4, 5) or args[0] != "--gui01-approved"
            or (len(args) == 5 and args[4] != "--save-redacted")
            or not foreground_tty() or threading.active_count() != 1):
        print("GUI-01 preflight rejected", file=sys.stderr)
        return 2
    directory = os.path.dirname(os.path.abspath(__file__))
    probe = os.path.join(directory, "console-observer")
    source = os.path.join(directory, "console-observer.swift")
    launcher = os.path.join(directory, "console-observer-launcher.py")
    def reviewed():
        return (private_directory(directory) and reviewed_file(source, args[1])
                and reviewed_file(launcher, args[2])
                and reviewed_file(probe, args[3], executable=True))
    stopped = False
    def request_stop(_sig, _frame):
        nonlocal stopped
        stopped = True
    handlers = {}
    try:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP,
                    signal.SIGQUIT, signal.SIGTSTP):
            handlers[sig] = signal.signal(sig, request_stop)
        if not reviewed() or stopped:
            print("GUI-01 provenance rejected", file=sys.stderr)
            return 2
        mapping = private_mapping(lambda: stopped)
        if mapping is None or stopped or not reviewed():
            print("GUI-01 input or provenance rejected", file=sys.stderr)
            return 2
        run = str(uuid.uuid4())
        print("GUI-01 run " + run + ": keep A active; independent 60s deadline.",
              file=sys.stderr, flush=True)
        result = supervise(probe, ["--observe", run, "GUI-01", "30"],
                           mapping, timeout=45, cap=MAX_TRACE_BYTES,
                           live=True, cancelled=lambda: stopped)
        if stopped or not trace_candidate(result, run, "GUI-01", 30):
            print("GUI-01 inconclusive: no complete candidate", file=sys.stderr)
            return 1
        # Do not display raw rows, including on rejection.
        rows = [json.loads(line) for line in result[2].splitlines()]
        aliases = [row["console"] for row in rows if row["event"] == "snapshot"]
        stable = bool(aliases) and all(alias == "A" for alias in aliases)
        if len(args) == 5:
            name = save_candidate(directory, run, result[2])
            print("Redacted candidate saved: " + name, flush=True)
        print("GUI-01 candidate: stable A; independent review required" if stable
              else "GUI-01 inconclusive: aliases not consistently A", flush=True)
        return 0 if stable and not stopped else 1
    except Exception:
        print("GUI-01 rejected or incomplete; check local cleanup", file=sys.stderr)
        return 1
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)


def live_preflight_self_test():
    # Only synthetic file contents and UIDs; no actual terminal input,
    # account lookup, native observation, or invocation of live mode.
    from unittest.mock import patch
    # Force the isatty/tcgetpgrp race without an actual foreground terminal.
    with patch.object(sys, "platform", "darwin"), \
            patch.object(os, "getuid", return_value=12345), \
            patch.object(os, "geteuid", return_value=12345), \
            patch.object(os, "isatty", return_value=True), \
            patch.object(os, "tcgetpgrp", side_effect=OSError("synthetic")):
        if foreground_tty():
            return False
    if not valid_mapping(b"12345 12346\n", 12345):
        return False
    for bad in (b"", b"12346 12345\n", b"12345 12345\n",
                b"012345 12346\n", b"12345 4294967294\n",
                b"12345 12346\nx", b"12345\t12346\n"):
        if valid_mapping(bad, 12345):
            return False
    with tempfile.TemporaryDirectory() as raw:
        directory = os.path.realpath(raw)
        path = os.path.join(directory, "fixture")
        with open(path, "wb") as file:
            file.write(b"synthetic")
        os.chmod(path, 0o600)
        digest = hashlib.sha256(b"synthetic").hexdigest()
        if not private_directory(directory) or not reviewed_file(path, digest):
            return False
        if reviewed_file(path, "0" * 64) or reviewed_file(path, digest, executable=True):
            return False
        os.chmod(path, 0o700)
        if not reviewed_file(path, digest, executable=True):
            return False
        os.chmod(path, 0o722)
        if reviewed_file(path, digest):
            return False
        os.chmod(path, 0o600)
        link = os.path.join(directory, "link")
        os.symlink(path, link)
        try:
            if reviewed_file(link, digest):
                return False
        except OSError:
            pass
        os.chmod(directory, 0o755)
        if private_directory(directory):
            return False
        os.chmod(directory, 0o700)
        # Synthetic evidence file only; exercise no-overwrite and permissions.
        run = "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4"
        name = save_candidate(directory, run, b"synthetic fixture\n")
        saved = os.path.join(directory, name)
        if stat.S_IMODE(os.stat(saved).st_mode) != 0o600:
            return False
        try:
            save_candidate(directory, run, b"not permitted")
            return False
        except FileExistsError:
            pass
        with open(saved, "rb") as file:
            if file.read() != b"synthetic fixture\n":
                return False
    return True


def self_test(probe):
    if not live_preflight_self_test() or not trace_self_test(probe):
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
    if args and args[0] == "--gui01-approved":
        return live_gui01(args)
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
