"""Development-only OFFLINE launcher fixture; no live observer entry point.

Use only the freshly compiled, reviewed probe supplied by XCTest. No real
account input, shell execution, files containing UID mappings, or services.
"""
import errno
import fcntl
import os
import select
import signal
import sys
import threading
import time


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


def self_test(probe):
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
