# CG-P08-013-R49 — VM preflight and terminal input review

R48 `71657490bcae8389b92d37255f8aac32c2d40b20`, CI #161 / Run ID `48052991798` / Attempt 1 / Job ID `147431204535`: exact main push, 62/62 steps, 628 XCTest methods, 41 BAT-102 fixture methods, named standalone observer/launcher test passed, zero failures. Actual CI digest log: observer source `99df16500d2841762a3b22494b02aec25f16f2a04bc8f82afad5184a1b9a887e`, binary `df4d5a65b1da0f10499d3f81f97b410406e0b58190d1da4567c00327c3a28fcb`, launcher source `633958776b529cf46422a24fe3c921c3c582af873eae7cc00eb3fa4837008e96`, target arm64-apple-macosx13.0. R48 has offline evidence only.

Owner approved A (prepare isolated VM), not actual environment/actions. No actual VM connection, account check or GUI run occurred.

## R49 focused review

The R48 foreground preflight could raise an unhandled OSError if the terminal vanished between isatty and tcgetpgrp. Return false in that case without local traceback; add a mocked race check in the existing offline self-test. Hidden mapping now starts its input time budget before terminal setup, verifies effective no-echo/noncanonical settings, checks cancellation/time/foreground again after each read, and clears the mutable buffer even if terminal restoration fails. This is defense in depth, not secure zeroization or a guarantee of restoration on SIGKILL/suspension/terminal loss. Prompt/output and terminal system calls can still block; the human deadline and operator control are required. No TTY behavior or actual signal forwarding has been verified in a GUI environment.

No product code, workflow, privileges, new dependencies or observation scope changes. Do not broaden the test suite indefinitely as a substitute for GUI evidence. R49 CI pending.

## Owner VM preflight (read-only, no observation)

Run only in the intended existing isolated VM, normal GUI terminal, without sudo. The following queries OS version/build, architecture and installed developer-tool availability. Do not install tools if unavailable or paste paths, hostnames, usernames or UID. Commands are read-only, do not change settings or create files deliberately; no backup is needed. If a developer-tool install prompt occurs, cancel it. Return only the printed metadata or a generic error.

```sh
sw_vers -productVersion
sw_vers -buildVersion
uname -m
if xcode-select -p >/dev/null 2>&1; then
  xcrun --sdk macosx --show-sdk-version
  xcrun swiftc --version
  /usr/bin/python3 --version
else
  printf '%s\n' 'Developer tools not configured'
fi
```

Separately confirm: this is an isolated disposable VM (not a daily-use Mac); two already-existing standard non-admin GUI accounts A and B; operator can log into A and stay at the console; no important unsaved work. Do not provide account identifiers. No account creation, system configuration, tool installation, snapshots or restoration are authorized by this preflight. If no accounts or tools, report only the missing item and await separate scope approval.

## Decision and remaining gate

After exact R49 CI and VM prerequisites, prepare exact reviewed local build commands and obtain explicit approval for a single stable GUI-01 30-second observation, owned-direct-child bounded TERM/KILL cleanup if necessary, and optional local redacted trace saving (default off, no upload). Verify local source hashes against reviewed commit and record local binary hash; do not use the runner binary digest as local build approval. User may choose no trace saving, but without sufficient reviewable evidence the case remains inconclusive. No switch, logout, sleep or additional GUI case authorized. No root, Helper, battery changes or production XPC. Real GUI-01–10 NOT_RUN, BAT-102 S28/P5/B2 unchanged. AC-023/032 freshness authority remains blocked; AC-008/017/030/033/035 partial.

Next R50: verify R49 CI, repair same task if failed, then assess owner-provided VM metadata and prepare exact local build/preflight; actual observation requires separate explicit approval. If unsuitable VM or missing data, keep GUI work blocked and pursue other independently approved project work instead of synthetic revisions.
