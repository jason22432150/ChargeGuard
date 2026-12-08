# CG-P08-013-R47 — live diagnostic readiness and first owner decision

Status: offline candidate verified; live launch NOT_READY / NOT_RUN. No production authorization. R46 `dfe9033e4a756c044752ac5715a62060bfdeea5d`, CI #159 / Run ID `48042876344` / Attempt 1 / Job ID `147396452632`: exact main push, 62/62 steps, 628 XCTest, 41 BAT-102 fixture methods, zero failures. Named StandaloneConsoleProbeTests.testStandaloneProbeCompilesAndOfflineSelfTests passed. Actual runner log records observer source SHA-256 `99df16500d2841762a3b22494b02aec25f16f2a04bc8f82afad5184a1b9a887e`, observer binary `df4d5a65b1da0f10499d3f81f97b410406e0b58190d1da4567c00327c3a28fcb`, launcher source `86ffbbdf258aca62b4002793e97f093a1465b4152391ff8204c62f57c5d85046`, target arm64-apple-macosx13.0. The CI-built temporary binary is not an operator distribution artifact.

## 1. Consolidated boundaries

| Component | Evidence | Remaining |
|---|---|---|
| Public console API | SDK build and bounded native API lifecycle tests in runner | actual GUI transitions, independent session truth, Intel and macOS 13 runtime |
| Swift observer | compile, synthetic clock, redaction, fixed trace encoder, mapping reader | real event delivery, wake/known gap coverage, actual cleanup and interrupted output |
| Python launcher | offline spawn/FD3, descriptor sentinel, bounded capture and direct-child timeout/reap | live foreground TTY, no real mapping input, cancellation forwarding and private output |
| Trace parser | actual Swift fixture plus negative structural tests | no authentication, no proof of completeness, no classification of interrupted traces as complete |
| Build provenance | exact checkout and per-build digests from CI | independent local build/verification, reviewed path and owner-controlled workspace |
| Product | offline mock evidence S28/P5/B2 | production peer binding, cross-UID arbitration, freshness authority and independent executor evidence |

Do not count CI runs, revision count, or synthetic test count as product completion. The remaining GUI investigation is not a substitute for the production gates in the BAT-102 contract. No new architecture, service, account or privilege is approved.

## 2. Proposed first live scope — owner approval required

Prefer an existing isolated macOS VM, with the owner present at the VM console, a supported macOS >=13 release and two already-existing disposable standard GUI accounts (A and B). The actual OS build, architecture, VM/physical status and local Swift SDK availability are unconfirmed. Do not disclose real usernames or UIDs in chat. The assistant has no verified direct access to the VM or its GUI; owner-operated observation and independent worksheet are required unless a separate verified tool/access arrangement exists.

Propose a single 30-second stable-A run (GUI-01), including normal expiry and cleanup observation (GUI-10 aspects, not a separate completed GUI-10 attempt). No switch, lock, logout, sleep, account creation/deletion, settings change, snapshot/restore, privilege escalation or hardware operation. The operator keeps an independent 60-second elapsed deadline (not a software guarantee) and stops the run on unexpected prompts, instability, privacy or cleanup problems. Initial positive control only; the R39 suggested three completed attempts per feasible case/platform remain a subsequent scope, not silently preapproved. No transition scenario until reviewed and explicitly approved. Unknown console alias or incomplete trace is inconclusive.

Approval request: (A) existing isolated VM, identify OS version/build and architecture and confirm existing disposable standard accounts and willingness to run this limited stable observation; (B) defer live testing if no suitable VM/accounts or operator availability. Do not create accounts, change settings or use the daily-use Mac based on generic "continue". If prerequisites are missing, report them; obtain a separate decision before any account or system changes. Approval of the plan is not approval of root, Helper, signing policy, production control or actual battery writes.

## 3. R48 implementation/acceptance scope (preparation only)

Keep the offline fixture behavior and mandatory CI checks. Prepare a separate gated development live entry point, initially limited to stable GUI-01. Do not run it in CI or use real mappings until owner and readiness checks pass. Avoid introducing a generic arbitrary-executable supervisor UI.

- Review exact sources and compile in owner-controlled local directory, no download-and-execute, no root, no writable shared path, no installation. Record source commit and source/binary SHA-256, toolchain and OS/architecture; compare to explicitly reviewed build evidence, not the CI binary digest for a different local build. Reject unreviewed artifacts and document path replacement/race limitations.
- Foreground terminal check and privately entered bounded alias mapping; no UID in argv, env, history, stdout/stderr, files or chat. No automatic account enumeration; no unbounded/echoing input fallback. Ensure terminal restoration and cancellation on error. Transfer only dedicated pipe read endpoint to fd 3; close writer and unused endpoints. Maintain conservative descriptor isolation; if a race-free allowlist cannot be achieved in the candidate, document the trusted single-process assumption and reject unexpected inheritance rather than claim production isolation.
- Preserve controlling TTY stdin; current offline launcher deliberately uses /dev/null and must not be repurposed unchanged. Bound captured redacted output at 512 KiB, 1024 rows and 1024 bytes/line; no raw output forwarding. Independent operator deadline, cooperative cancellation and owned direct-child cleanup; never signal unrelated processes. Treat signaled exits, timeout, truncated/incomplete traces and lost cleanup evidence as inconclusive or failed per worksheet, never success. The launcher cannot guarantee deadlines while itself suspended or kernel is unreapable. Any manual forced termination requires separate approval unless expressly included in owner-approved bounded cleanup scope.
- Only normal durationReached, zero exit and valid structural candidate are eligible for manual review. GUI-01 requires independent stable A and known A observation; no proof from a parser boolean or merely unknown alias. Current stop timestamp is post-cleanup, not exact end. Later GUI-08/09 cancellation/gap investigations require explicit interrupted-trace treatment; do not broaden the positive-candidate parser to make them pass.
- Local evidence handling: retain only owner-approved redacted trace and independent worksheet; no auto-upload; do not output raw rejected records. Record failed/inconclusive attempts as such. Saving evidence is opt-in and owner-controlled.

Acceptance for R48 preparation: offline CI verifies existing tests plus any new launch-interface/preflight/negative checks; source inspection confirms no product dependency, service or hardware path. Real approval and GUI execution are separate. If no safe implementation is available, keep live mode disabled and report specific blocker rather than continuing indefinite synthetic revisions.

## 4. Decision and next action

R47 changes documentation only: no live launcher, command execution on owner machine, actual GUI test, source/Package/workflow/permissions change. All GUI-01–10 NOT_RUN. BAT-102 S28/P5/B2 unchanged; AC-008/017/030/033/035 partial and AC-023/032 blocked. Production gates remain denied.

R48: verify R47 exact CI, prepare the narrow live launcher and owner-reviewed build/operation instructions within the above boundaries; if CI fails, repair R47 first. Owner decision on test environment is required before any live use, not before safe offline preparation. If deferred, keep the native path denied and discuss alternative project work rather than claiming OS acceptance.

## R48 — gated GUI-01 launcher candidate

Owner agreed A (prepare isolated macOS VM read-only validation, confirm environment/accounts before execution). R47 `22fde76de64086fa64c57dc8582ed610548c7d06` CI #160 / Run ID `48050416031` / Attempt 1 / Job ID `147422412495`: exact main push, all 62 steps, 628 XCTest, 41 BAT-102 fixture methods and named standalone test passed, zero failures. [R48 candidate and limits](CG-P08-013-R48-gui01-launcher-candidate.md) records explicit local hash checks, fixed private sibling paths, foreground hidden input, limited GUI-01 supervision, strict output and opt-in exclusive private redacted trace file, plus offline negative/fixture tests. Actual live TTY and GUI unverified; no live execution, real mapping, production dependency, service, hardware or privilege change. R48 CI pending. GUI-01–10 NOT_RUN; S28/P5/B2 unchanged.

Next R49: verify R48 CI; review candidate and confirm actual VM prerequisites and separate GUI-01 operation/termination/evidence approval. If failure, repair same task first.
