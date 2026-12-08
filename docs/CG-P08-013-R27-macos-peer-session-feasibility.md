# CG-P08-013-R27 — macOS peer/session feasibility

Baseline R26 2ced8272638ffe6b2880177de278a23b8fcd2f69; CI #139 / 47823704426 / Attempt 1 / main push success. Package.swift: Swift tools 5.9, macOS 13 minimum. AnonymousXPC.swift remains same-process anonymous fixture using PID/EUID, not production authentication. Extend, do not replace, CG-P08-012-R01 and R03 contracts.

## Official evidence and boundaries
- [NSXPCConnection](https://developer.apple.com/documentation/foundation/nsxpcconnection): EUID, PID, auditSessionIdentifier (BSM audit session) are connection metadata, not code signature or active-console proof. Never authorize from payload or PID lookup alone.
- [Apple DTS](https://developer.apple.com/forums/thread/681053) confirms NSXPCConnection setCodeSigningRequirement introduced in macOS 13 and low-level XPC peer signing requirement in macOS 12. [Foundation requirement API](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:)): candidate for mutual peer enforcement before processing requests; verify with actual SDK and signed artifacts. Do not assume newer lightweight requirements (14.4) on 13. No signing identity chosen, no transport selected.
- [Console user](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorecopyconsoleuser(_:_:_:)) only reports primary console, not background sessions. [Console key](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorekeycreateconsoleuser(_:)) candidate for change notifications; notification is a trigger to reread, not authoritative session inventory.
- [Fast user switching](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPMultipleUsers/Concepts/FastUserSwitching.html), [resign active](https://developer.apple.com/documentation/appkit/nsworkspace/sessiondidresignactivenotification), [become active](https://developer.apple.com/documentation/appkit/nsworkspace/sessiondidbecomeactivenotification): local GUI lifecycle signals; not proof of system-wide logout. A switch out is not logout. No evidence that daemon receives all events.
- [Endpoint Security](https://developer.apple.com/documentation/endpointsecurity) requires special entitlement; not an approved dependency. Do not assume access or adopt it as fallback.

## Read-only validation plan
1. SDK compile/link probe targeting macOS 13 for public Foundation/SystemConfiguration APIs; verify availability in installed SDK, then run on actual 13 and newer supported releases, Intel and Apple Silicon where available. CI newer runner is not runtime proof of 13.
2. Unprivileged local observer: capture only current console UID or unknown, monotonic observation time, event type and local generation; no names, secrets, full audit tokens, persistence or network. Subscribe then sample; resample after notification, wake or observer restart. Unknown, transition, observer failure or stale evidence denies future mutation; no mutation in probe. Same UID after A→B→A must invalidate old generation; missed/coalesced notifications remain a limitation, not a proof of freshness.
3. Later approved signed two-process fixture: mutually enforce requirements, verify accepted and rejected signing identities and OS metadata, reject claimed identity in payload. Test mismatched UID/session, stale connection after switch/reconnect, wrong signature and invalidation. No service registration or root for initial same-user probe; cross-UID transport remains a separate approved integration task.
4. Real GUI test matrix on disposable accounts: A active, A→B with A still logged in, B→A, login window/unknown, B background logout while A remains active, active logout, sleep/wake, observer restart and missed events. Distinguish actual logout from disconnect or switch; use independent operator-recorded ground truth. If exact background logout cannot be observed, retain AC-017 P; do not revoke unrelated active writer on guessed logout. Require zero hardware calls and no automatic restore.
5. Report OS version, architecture, SDK, event ordering and redacted results; no user changes, service registration, real signing policy or battery mutation in R27.

AC-008/017 remain P; S28/P5/B2 unchanged. No actual macOS probe, SDK compile, signing or cross-UID test executed in R27. Independent executor evidence and AC-023/032 remain outstanding.

## Next
CG-P08-013-R28: verify R27 CI; inspect existing console/session observation utilities and add a standalone non-mutating SDK/console observation test only if absent, without changing transport or production permissions. Actual multi-user GUI test remains separate.


## R32 — native console API evidence reconciliation (2026-12-08)

This section integrates **executed CI evidence** for the R28–R31 test-only probes; it does not approve a production session observer, authenticate an XPC peer, or close BAT-102. The baseline remains R27 and the acceptance matrix remains **S28/P5/B2** (28 offline-evidenced, 5 partial, 2 blocked).

| Revision | Commit / observed CI | Read-only scope |
|---|---|---|
| R28 | `c1bbe16ca6722c3f385d3811c1d105a0915705fc`, CI #141, Run ID `47845540094`, Attempt 1, success | SCDynamicStoreCopyConsoleUser and SCDynamicStoreKeyCreateConsoleUser API compilation, unknown/UID classification; 609 XCTest, 0 failures. |
| R29 | `4f1303b99ea0f6497d5ed4b43ac8e6ba4321f545`, CI #142, Run ID `47847443722`, Attempt 1, success | Console key subscription registration and cleanup; 610 XCTest, 0 failures. |
| R30 | `615073c5ca8750d30ff514274757661834e4760d`, CI #143, Run ID `47853376907`, Attempt 1, failure | Added callback source/run-loop lifecycle probe, but XCTest compilation failed because CFString was passed where CFRunLoopMode was required. No execution claim. |
| R31 | `e816f194e5768ee281bb605302824af8f8a42b0c`, CI #144, Run ID `47856792438`, Attempt 1 failure/cancelled before a runner executed any steps; **Attempt 2 success**, Job ID `146809666152` | Replaced the mode with CFRunLoopMode(rawValue: CFString). Actual runner log: all **62/62 steps**, **611/611 XCTest**, **41/41 BAT-102 synthetic tests**, and **4/4 NativeConsoleObservationTests** passed, with zero failures. |

The R31 SDK compilation confirms `CFRunLoopMode(rawValue: CFString)`; see [CFRunLoopMode documentation](https://developer.apple.com/documentation/corefoundation/cfrunloopmode). [SCDynamicStoreKeyCreateConsoleUser documentation](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorekeycreateconsoleuser) identifies a subscription key for SCDynamicStoreSetNotificationKeys. This corroborates the API signatures but does not replace the executed CI evidence above.

The four native tests verify only:
- Unknown and invalid UID observations are not represented as an authenticated identity;
- public console snapshot and key APIs can be called without a write request;
- registration and removal of the console notification key in a local dynamic-store session;
- creation, installation, bounded run, removal and invalidation of a callback-capable run-loop source in a custom mode, **without generating a real console event**.

**Not verified:** actual callback delivery/order, rapid A→B→A fast-user-switch transitions, background logout, sleep/wake or observer restart, missed/coalesced notification recovery, cross-UID OS-enforced peer identity, code-signature mutual requirements, machine-wide locking, a trusted freshness/anti-rollback authority, independent hardware/restore executor traces, or a supported production Helper/XPC deployment. Console UID alone cannot authorize mutation. No production source, app permissions, service registration, workflow or hardware mutation changed for R32.

AC-008 and AC-017 remain **P**; AC-023 and AC-032 remain **B**. BAT-102 is **not accepted**. Production XPC/Helper/root and physical charge/discharge writes remain denied; any selection of a new freshness trust root or service/privilege architecture requires separate owner approval.

### Next after R32

CG-P08-013-R33: verify the R32 documentation commit's own CI, then inspect fail-closed observation/cleanup gaps suitable for a deterministic **read-only test fixture**. Do not substitute synthetic tests for actual multi-user GUI runs or assume that a callback is a trusted session authority. Prioritize required user-approved architecture decisions before production integration.

## R33 — fail-closed probe control flow review

R32 commit `6ad94890f8b544970c6b51d52ef099431907e2b3`, CI #145 / Run ID `47871888101` / Attempt 1 / Job ID `146813269861`: all 62 steps succeeded. This revision corrects escaped Markdown code spans and hardens only the existing native test probe.

Review findings: XCTest assertions are nonfatal. Previously a failed notification registration could still lead to a snapshot or run-loop setup; an invalid or uninstalled source could still lead to a run-loop call. R33 registers notification cleanup before attempting registration, explicitly fails and returns on registration failure in both probes, and fails and returns on invalid/uninstalled source. Existing deferred removal and invalidation remain active on early return. No failure is skipped or treated as success. The success-path assertions remain; no hardware control or production authorization is added.

Remaining evidence gap: CI exercises the actual API success path, but does not inject registration failure, source creation failure, source installation failure or cleanup failure. Deterministic test-only fault injection with positive and negative controls is still needed; do not intentionally disrupt the system dynamic store. Callback delivery and real cross-UID behavior remain unverified. S28/P5/B2 unchanged; production permissions remain denied.

### Next after R33

CG-P08-013-R34: verify R33 CI, then add deterministic test-only failure/cleanup coverage if a narrow seam can reuse the actual probe control flow without introducing production architecture or weakening native tests.

## R34 — deterministic callback lifecycle fault injection

R33 commit `7faa9c23b9f37f972373f499fd04f5ccb3e3764d`, CI #146 / Run ID `47875655758` / Attempt 1 / Job ID `146826490965`: 62/62 steps succeeded.

The existing native callback test now shares a private, synchronous test-only lifecycle with an injected fixture. Native registration, source creation, validity checks, installation, bounded run, removal, invalidation and notification cleanup still use real public APIs. Cleanup checks now execute on early return as well as the normal path; failures accumulate in order, including cleanup errors after setup failures. The separate native snapshot/registration probe is unchanged.

Three new XCTest methods cover positive execution order, four individual setup failures (registration, creation, invalid source, installation), and combined removal/invalidation/notification cleanup failures plus registration and cleanup failure together. Exact call traces check no run after failed setup and no skipped subsequent cleanup. Faults are synthetic, not actual SystemConfiguration failures. No production code, privilege, workflow, transport or hardware behavior changes. R34 CI is pending; do not claim the new tests passed until its own run and log are verified.

S28/P5/B2 unchanged. Actual callback delivery, cross-UID behavior and persistent freshness remain unverified; BAT-102 not accepted.

### Next after R34

CG-P08-013-R35: verify R34 CI and named test results. Review the separate native snapshot registration path for a similarly narrow fault-injection seam, including stale/unknown evidence, without promoting console UID to authentication.

## R35 — snapshot observation fault injection

R34 commit `ab31d905a0d5df0c3c9ddc0d565ab38127dfa9c7`, CI #147 / Run ID `47880169698` / Attempt 1 / Job ID `146842439008`: 62/62 steps succeeded. Actual log confirms 614 XCTest methods, 41 BAT-102 fixture methods, and all seven NativeConsoleObservationTests (including the three R34 additions), zero failures.

The registered native snapshot probe now shares a private synchronous test-only flow with three deterministic fixture tests. Registration failure prevents sampling; cleanup always runs and any recorded failure suppresses the observation. Unknown console, root and sentinel UID remain unknown. Nonfinite, negative or backward clock evidence and invalid duration budgets are rejected; elapsed sample duration exceeding the fixture budget is rejected, while the exact boundary is accepted. The native probe uses the real monotonic uptime and a greatest-finite duration budget to avoid imposing an unapproved production timeout; the independent public API snapshot and callback tests remain unchanged.

The duration check covers only the observed sampling interval, not event freshness, age after return, missed transitions, persistent rollback or trusted session identity. No production freshness timeout is chosen. Synthetic faults do not disrupt SystemConfiguration. No production source, privilege, workflow or hardware changes. S28/P5/B2 unchanged. R35 CI pending.

### Next after R35

CG-P08-013-R36: verify R35 CI and named tests, then review the observation-generation and invalidation contract for a deterministic test-only fixture covering stale evidence after return and transition signals, without selecting a production trust root or enabling mutation.

## R36 — diagnostic evidence generation fixture

R35 commit `713a7c80a418e02995971caaf2ef88144ba1d1e9`, CI #148 / Run ID `47882956322` / Attempt 1 / Job ID `146852316924`: build-test succeeded; actual logs confirm 617 XCTest methods, 41 BAT-102 fixture methods and all ten NativeConsoleObservationTests, zero failures.

Three new test-only methods exercise age after sampling, invalid clock/budget, generation mismatch including A-B-A UID recurrence, and unknown/failed-refresh evidence. Generation values and clock budget are injected fixture inputs; the model does not implement a generation producer, actual callback delivery, concurrency, persistent rollback protection or authentication. No production source, hardware, privilege or workflow changes. S28/P5/B2 unchanged. R36 CI pending.

### Next after R36

CG-P08-013-R37: verify R36 CI and named tests, then review transition-during-sampling and generation producer failure cases in a deterministic diagnostic-only fixture.

## R37 — generation producer and sampling interval fixture

R36 commit `dd04f9799080336828d11015d345ad752d695a10`, CI #149 / Run ID `47970376669` / Attempt 1 / Job ID `147154649884`: push on main, build-test succeeded. Actual runner logs identify the exact commit and confirm 620 XCTest methods, 41 BAT-102 fixture methods and all 13 NativeConsoleObservationTests, zero failures.

Four new test-only methods model an in-memory optional generation counter and a capture bracket around the snapshot including its cleanup. A stable known snapshot may yield diagnostic evidence; a generation change (including two transitions with the same observed UID), unavailable generation before or after capture, unknown snapshot or invalid timestamp suppresses it. Counter overflow permanently invalidates this fixture instance rather than wrapping; transition after invalidation cannot restore it. No OS notification is synthesized, and generation changes are injected synchronously. The fixture does not prove real event delivery, concurrent atomicity, observer restart, durable freshness, peer authentication or a production generation source. No production, hardware, privilege or workflow changes. S28/P5/B2 unchanged. R37 CI pending.

### Next after R37

CG-P08-013-R38: verify R37 CI and named tests, then review observer restart and missed/coalesced transition limitations; distinguish deterministic fixture coverage from actual OS session evidence. Do not select a production trust root or enable mutation without approval.

## R38 — observer epoch, delivered hints and known gaps

R37 commit `a5ecc097957e1a82c409d7560119703a5fd2cb79`, CI #150 / Run ID `47979131973` / Attempt 1 / Job ID `147183887251`: push on main, build-test succeeded; all 62 steps, 624 XCTest methods, 41 BAT-102 fixture methods and 17 NativeConsoleObservationTests passed, zero failures. Actual runner logs confirm the four R37 methods and exact checked-out SHA.

R38 adds three deterministic test-only cases: a new observer epoch with repeated UID/counter rejects old evidence, one delivered coalesced hint invalidates prior evidence without reconstructing transition count or order, and an explicitly detected observation gap invalidates the producer until a fresh epoch and known sample. Process-local object identity is a fixture boundary only, not a proposed persistent or cross-process trust root. A fresh diagnostic sample is not authorization.

Critical limit: when A→B→A happens with no delivered hint or observable error, the same UID, epoch and generation may be indistinguishable from no transition. Neither the existing age budget nor these tests establish event completeness. A known gap can be rejected; an undetected gap cannot be inferred from these inputs. A coalesced console hint does not identify a background logout or its affected session. Do not treat UID equality, callback registration or a short polling interval as authenticated freshness. No production source, workflow, privileges or hardware changes. S28/P5/B2 unchanged; AC-008/017 remain P, AC-023/032 remain B. R38 CI pending.

### Next after R38

CG-P08-013-R39: verify R38 CI and named tests, then reconcile the read-only evidence and prepare a bounded real macOS GUI multi-user observation protocol with independent ground truth, redacted traces, explicit stop criteria and required user approvals. Do not continue adding equivalent synthetic tests as substitutes for OS evidence. No service installation, root, actual account changes or hardware writes without separate approval.

## R39 — verified R38 and GUI observation protocol

R38 commit `44cf6dad81674cc352a59904db844766f865d33c`, CI #151 / Run ID `47983920817` / Attempt 1 / Job ID `147199590422`: main push, build-test succeeded; actual logs confirm 62 steps, 627 XCTest methods, 41 BAT-102 fixture methods, 20 NativeConsoleObservationTests, zero failures. All three R38 methods passed.

[Bounded real macOS GUI observation protocol](CG-P08-013-R39-gui-observation-protocol.md) records the scenario matrix, independent operator ground truth, privacy boundaries, stop criteria and explicit approvals. Documentation only; no live GUI action, probe implementation, production source, workflow or privilege changes. S28/P5/B2 unchanged. R39 CI pending.

### Next after R39

CG-P08-013-R40: verify R39 CI, then prepare the standalone bounded read-only diagnostic probe and its compile/fixture checks. No live GUI scenario or system/account change without separate owner approval.

## R40 — standalone development-only observation candidate

R39 CI #152 / Run ID `48003540702` / Attempt 1 / Job ID `147264161199`: 62 steps, 627 XCTest methods, 41 BAT-102 fixture methods and 20 NativeConsoleObservationTests passed at exact commit `8eb1883c840455baffaf8f2a0cd81eb6caf649d1`.

See [R39 protocol, R40 appendix](CG-P08-013-R39-gui-observation-protocol.md#r40--standalone-development-probe-implementation). R40 adds isolated source and a compile/offline-self-test XCTest. No live observer scenario, production source, Package.swift product, workflow, privilege or hardware changes. S28/P5/B2 unchanged. R40 CI pending.

### Next after R40

CG-P08-013-R41: verify R40 CI and the standalone test, then review the diagnostic candidate's evidence/termination paths and provenance before any live test approval.

## R41 — standalone probe compilation repair

R40 commit `b9708545b17813c13f3ac9686fd128d839e25bde`, CI #153 / Run ID `48005864815` / Attempt 1 / Job ID `147271799067`: main push, Build succeeded; Unit tests failed, 628 XCTest methods executed with 1 failure. The standalone probe compiler failed in testStandaloneProbeCompilesAndOfflineSelfTests. Actual diagnostics: lines 259/269 inferred top-level constants exposed private Cancellation/Trace types; line 139 ambiguous clock() against Darwin.clock(). Later required CI checks were skipped, so R40 is not verified and its self-test did not run.

R41 moves the executable entry-point logic into a private main() function, keeping implementation types local without widening visibility, and renames the monotonic uptime helper and every call to monotonicUptime(). No intended change to observation, cancellation, data collection, output, tests, deployment target or permissions. Existing compile and offline self-test gate remains mandatory. No live GUI observation or hardware action executed. The broader evidence/termination/provenance review is deferred until this repair's own CI and named test pass. R41 CI pending. S28/P5/B2 unchanged.

Next CG-P08-013-R42: verify R41 CI and standalone self-test, then resume the deferred evidence/termination/provenance review. If CI fails, repair the same task before proceeding.

## R42 — diagnostic candidate safety review and clock hardening

R41 commit `3aa6bb1f6497c5cd00fc7c58062329b781c98a90`, CI #154 / Run ID `48010373345` / Attempt 1 / Job ID `147286558907`: main push, build-test succeeded. Actual log confirms exact SHA, 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods, zero failures, and testStandaloneProbeCompilesAndOfflineSelfTests passed. Runner macos-15-arm64, Swift 6.1.2, Xcode 16.4; deployment target 13, not runtime verification of 13 or Intel.

Source review found that elapsed-clock rollback between emitted rows was not checked during idle waits, and a delivered hint at cancellation/deadline could be lost behind a normal stop marker. R42 checks clock samples before and after native reads/run-loop waits, latches generation unavailable on nonfinite/backward clock, and reports an observed pending hint at the stop boundary as a gap with failure rather than taking an out-of-window sample. Added offline clock tests; existing gates retained. The XCTest explicitly provides non-TTY stdin and tests syntactically valid observe arguments being rejected before subscription. It also prints source and compiled binary SHA-256 and target; these are CI provenance observations, not a signature, reproducible-build guarantee or proof of a future operator binary. The temporary binary is removed as before. No approved live GUI action occurred.

Remaining review findings: raw disposable UID arguments are not emitted in traces but may be visible to local process inspection or shell history; use no real account UID until a private input interface is reviewed and implemented. The TTY gate is not proof of a graphical session or an operator's approval. Buffered output can be lost on logout or forced exit and blocking stdout may prevent timely termination after cleanup; SIGINT/SIGTERM are handled cooperatively, not a hard watchdog. No independent wake notification, session inventory or exact background logout detection; silent event loss and coalescing cannot establish continuity. A nonzero exit, missing terminal record or ambiguous trace cannot be treated as successful evidence. Source review and fixture checks do not establish real cleanup, actual delivery, privilege isolation of a production service or independent executor evidence. Live observation remains unapproved. No production source, workflow, hardware, service or privilege changes. S28/P5/B2 unchanged. R42 CI pending.

Next CG-P08-013-R43: verify R42 CI including standalone compile/self-test, non-TTY rejection and digest log; address the raw UID argument exposure using a bounded private input design and review output termination. Keep GUI scenarios NOT_RUN and production control denied.

## R43 — private mapping input and output-stop review

R42 commit `efce91cf34ca5aad868ee6c4429ab73573cfda99`, CI #155 / Run ID `48015600170` / Attempt 1 / Job ID `147303773586`: exact main push, all 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods and named standalone test passed, zero failures. CI digest log: source SHA-256 `90447d96a0d87d3bc588e41ef486973c0877feb829043ec401e6983b1d74d68a`, binary SHA-256 `8c6e420399329f7660533aa746f66046d8fc03dd85f729ee3a39c469cfc73ca3`, target arm64-apple-macosx13.0.

R43 supersedes the R40 candidate interface: --observe RUN_UUID GUI-XX SECONDS, with dedicated inherited read-only pipe on fd 3 containing exactly two nonzero, distinct decimal UIDs separated by one ASCII space and terminated by newline followed by EOF. Raw UID argv is rejected. No environment variable, mapping file or actual account input added. The reader validates FIFO descriptor type/access mode (this does not prove anonymous origin), uses nonblocking reads with a five-second awake-time budget, rejects malformed/oversized/trailing input, timeout, cancellation and clock anomalies, restores open-file-description flags and closes the transferred descriptor. A trusted development launcher must own the dedicated pipe, close the writer, and obtain mapping privately; not implemented in R43. No raw mapping in argv, trace or errors; this is exposure reduction, not protection against privileged inspection, memory inspection, malicious launcher or other pipe holders. Changing flags affects shared open-file-description state until restoration; require exclusive read endpoint. No guarantee of zeroization. No live user input or GUI action approved. Offline self-test uses synthetic mapping and tests actual pipe reader (success, malformed/trailing, oversized, cancellation, stalled writer, non-pipe), parser rejection and existing trace checks. XCTest checks new valid syntax with non-TTY stdin and legacy argv rejection; CI does not start live observation.

Output review: after native cleanup, request cancellation of signal sources and restore default SIGINT/SIGTERM dispositions before emitting buffered trace so normal signals can terminate a blocked output stage. This is not a hard output deadline; signal-source teardown/transition, blocked sink and actual signal termination have not been tested in a live run. Traces with missing records, nonzero/signal exit or ambiguous operator evidence remain inconclusive. Sleep/wake and silent losses remain unproven. No production source, package, workflow, privileges or hardware changes. S28/P5/B2 unchanged; GUI-01–10 NOT_RUN. R43 CI pending.

Next CG-P08-013-R44: verify R43 CI and named self-test/digest; review a private bounded development launcher and termination test strategy, including descriptor transfer and redacted output without live accounts. Do not run GUI scenarios or enable mutation without separate approval.

## R44 — cross-process descriptor and bounded supervisor fixture

R43 commit `e463bc246b6c8767f2ac7e9a6539d5208c3091ec`, CI #156 / Run ID `48020433059` / Attempt 1 / Job ID `147319884828`: exact main push; all 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods and standalone test passed, zero failures. Actual log source SHA-256 `0e47bfe45bbbaefba325ccacbf5e571238aa10eb6ddb6268e28b467c3dfd4d60`, binary SHA-256 `4cf6f999e6b5dab800377a665ca8e5df59d887176d337507a190dca02be404f5`, target arm64-apple-macosx13.0.

R44 adds an offline-only Python launcher candidate under scripts/dev and a Swift --mapping-self-test mode that invokes the real reader on fd 3 with fixed synthetic data, never observing the console. The launcher creates anonymous pipes, moves endpoints above reserved descriptors, uses posix_spawn file actions to map the read endpoint to fd 3 and redirect output, closes its writer before spawn to provide EOF, captures at most 4096 bytes, and supervises its own unreaped direct child with a monotonic deadline and bounded TERM/KILL/reap attempts. No shell, real account mapping, new product dependencies, service or live GUI command. XCTest runs the launcher against the freshly compiled probe, checks exact redacted success/rejection output, and uses synthetic Python children to exercise timeout/signaled exit and output overflow. This is real child-process supervision in offline fixtures, not live observer termination or proof of blocked-sink recovery. CI runs no --observe native subscription. R44 CI pending.

Remaining: no live launcher or private operator input; inherited fd allowlist, signal forwarding/cancellation races, real trace parsing and provenance gate for operator binary, stdout backpressure, suspend/deadline and unreapable process limitations require review. A caller-supplied probe path is suitable only for trusted offline CI, not an authenticated executable. No arbitrary process killing or native mutation. No production source, package, workflow or permission changes. GUI-01–10 NOT_RUN; S28/P5/B2 unchanged.

Next CG-P08-013-R45: verify R44 exact CI including launcher self-test, review descriptor ownership, fail-closed child cleanup and bounded capture; prepare live launcher only after resolving those gaps and do not execute actual GUI scenarios without separate approval.

## R45 — inherited descriptor snapshot and supervisor boundaries

R44 commit `ce40665f76537fd862e47345e36f27b5d8d9aa91`, CI #157 / Run ID `48032518707` / Attempt 1 / Job ID `147360892218`: exact main push, all 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods and standalone launcher/probe test passed, zero failures. Actual source SHA-256 `4aa3f09134b566b8c0af798bf9e11c8ba72ccbabdeb30d3bf2126dec1caae983`, binary SHA-256 `be2441920824f2304fccf3bd69b18804ce445258d974f23e4a6a4e8690880ef6`, target arm64-apple-macosx13.0.

R45 reviews inherited descriptor ownership and completion bounds. The dedicated offline launcher rejects multiple Python threads, snapshots inheritable descriptors via /dev/fd after preparing its pipes, and appends spawn close actions for non-reserved, non-owned inheritable descriptors. Snapshot/inspection failures propagate except EBADF (already closed). Reserved 0..3 remain explicitly replaced; known owned endpoints remain explicitly closed in the child. A high inheritable synthetic pipe sentinel checks actual child exclusion and that the parent's descriptor remains open and inheritable. This is a single-threaded trusted fixture check, not a race-free OS allowlist or proof against concurrent native threads or signal handlers opening descriptors; no live interface is enabled.

The completion check tests the deadline before accepting EOF and reaped status. Exact output-cap success and a child that announces readiness after ignoring SIGTERM are added; the latter must time out and be reaped with actual SIGKILL status. Only the launcher's own unreaped direct child may be signaled; waitpid ownership loss propagates, not treated as permission to signal an arbitrary PID. The XCTest now records the launcher source digest as well as observer source/binary digests. Existing tests remain. R45 CI pending.

Still unverified: external cancellation/signal forwarding, hard output deadline under a blocked destination or system suspension, fully race-free descriptor allowlist, process descendants, real trace completeness and live build provenance/approval. No new production dependencies, Package.swift, CI workflow, service, privilege or native control changes. Offline only; GUI-01–10 NOT_RUN, S28/P5/B2 unchanged.

Next CG-P08-013-R46: verify R45 CI and launcher digest; consolidate live-test readiness with explicit remaining blockers. Implement a strict redacted trace parser and outcome validation using existing schema, then review operator-facing launcher/approval boundaries. Do not accept real mapping or execute GUI scenarios until approved. Avoid treating more offline cases as OS evidence.

## R46 — strict redacted trace candidate validation

R45 commit `aaeb077c612d273fdcb432789b90c38b4d72ee6d`, CI #158 / Run ID `48041052436` / Attempt 1 / Job ID `147390162946`: exact main push, all 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods and named standalone launcher/probe test passed, zero failures. Actual digest log: observer source `4aa3f09134b566b8c0af798bf9e11c8ba72ccbabdeb30d3bf2126dec1caae983`, binary `be2441920824f2304fccf3bd69b18804ce445258d974f23e4a6a4e8690880ef6`, launcher source `08e88d8cd009ca14eba5ebc42351d3b2fb37f61cbd1a97346addad9cbfd3b4a6`, target arm64-apple-macosx13.0.

R46 implements a conservative Python JSONL candidate validator in the offline launcher. It accepts only successful supervisor/child exit and the complete durationReached subset of the existing Swift schema: strict UTF-8, newline termination, bounded bytes/lines/rows, no duplicate/extra/missing fields, exact JSON types and alias allowlist, expected run/scenario, single instance, contiguous sequence, finite nondecreasing elapsed time, observation timestamps inside the requested duration, terminal timestamps at or after it, start/subscription/snapshot followed by zero or more hint/invalidation/snapshot triples and stop/cleanup, incremented diagnostic generation with no terminal generation, no truncation, correct statuses. Unknown alias is structurally permissible, not positive GUI evidence. All cancelled, failed, interrupted, truncated or malformed traces are non-candidates; this is intentionally narrower than all valid diagnostic outputs. No raw rows/identifiers are returned or logged by the parser. The 512 KiB/1024 rows/1024 bytes per line are proposed parser bounds, not the current offline supervisor's 4096-byte cap; live capture remains unimplemented.

Swift shares the real JSONL encoder with a fixed synthetic trace mode, never calling observe or reading real account information. Launcher self-test obtains its actual emitted bytes from a child, validates them and checks altered inputs including duplicate keys, unknown/private fields, incorrect statuses, sequence/time/generation/instance/correlation, malformed UTF-8, size/truncation, missing/reordered events, cancelled/failed cleanup, nonzero/signal exit and supervisor failure. Tests stay within existing XCTest; no workflow changes. CI pending. A structurally consistent candidate is not authenticated, tamper-proof, proof of actual event completeness, successful independent operator observation or authorization. A fully consistent forged trace may pass. The stop timestamp is emitted after cleanup in current Swift and does not establish exact observation-end time. No live observation, real mapping, new production dependencies, privilege, service or hardware changes.

Live readiness: still require approved environment/actions, private operator input, trusted reviewed executable/source/build provenance, live launcher with capture bounds and independent deadline/cancellation/cleanup semantics, descriptor inheritance review, and independent operator worksheet. The current stdin /dev/null and offline supervisor settings are unsuitable for live TTY observation. No production trust root selected; AC-008/017/030/033/035 partial, AC-023/032 blocked; GUI-01–10 NOT_RUN; S28/P5/B2 unchanged.

Next CG-P08-013-R47: verify R46 CI and actual Swift-to-Python fixture; review the remaining live launcher and operator approval boundaries, then either prepare a narrowly scoped live candidate or identify the required owner decision. Do not treat further synthetic evidence as OS acceptance.

## R47 — live diagnostic readiness and owner decision

R46 commit `dfe9033e4a756c044752ac5715a62060bfdeea5d`, CI #159 / Run ID `48042876344` / Attempt 1 / Job ID `147396452632`: exact main push, 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods and named cross-language standalone test passed, zero failures; all three digests recorded in [R47 readiness](CG-P08-013-R47-live-diagnostic-readiness.md).

R47 consolidates verified offline evidence and remaining live gaps, proposes an owner-approved isolated-VM stable-A GUI-01 positive control only (30 seconds, no account/system/hardware changes), and defines R48 gated live launcher preparation. No live code/interface or owner-machine execution added. Owner environment/operation approval still absent. No production source, workflow or privilege changes. GUI-01–10 NOT_RUN; S28/P5/B2 unchanged. R47 documentation CI pending. R48 verifies R47 then prepares the narrow live launcher; live execution remains blocked until readiness and explicit approval.

## R48 — gated GUI-01 launcher candidate

Owner agreed A (prepare isolated macOS VM read-only validation, confirm environment/accounts before execution). R47 `22fde76de64086fa64c57dc8582ed610548c7d06` CI #160 / Run ID `48050416031` / Attempt 1 / Job ID `147422412495`: exact main push, all 62 steps, 628 XCTest, 41 BAT-102 fixture methods and named standalone test passed, zero failures. [R48 candidate and limits](CG-P08-013-R48-gui01-launcher-candidate.md) records explicit local hash checks, fixed private sibling paths, foreground hidden input, limited GUI-01 supervision, strict output and opt-in exclusive private redacted trace file, plus offline negative/fixture tests. Actual live TTY and GUI unverified; no live execution, real mapping, production dependency, service, hardware or privilege change. R48 CI pending. GUI-01–10 NOT_RUN; S28/P5/B2 unchanged.

Next R49: verify R48 CI; review candidate and confirm actual VM prerequisites and separate GUI-01 operation/termination/evidence approval. If failure, repair same task first.

## R49 — terminal preflight hardening and VM confirmation

R48 `71657490bcae8389b92d37255f8aac32c2d40b20` CI #161 / Run ID `48052991798` / Attempt 1 / Job ID `147431204535`: all 62 steps, 628 XCTest, 41 BAT-102 fixture methods and named standalone test passed, zero failures; actual source/binary/launcher digests recorded in [R49 VM preflight](CG-P08-013-R49-vm-preflight.md). R49 rejects terminal-disappearance OSError without traceback, verifies hidden terminal settings, checks input deadline/cancellation/foreground after reads and clears mutable input even on failed restoration. Existing tests retained; synthetic race regression added, not native GUI evidence. Read-only owner VM metadata checklist provided; no real account or GUI action authorized/executed. R49 CI pending; S28/P5/B2 unchanged, GUI-01–10 NOT_RUN. Next R50 verifies R49 then assesses actual VM metadata and separate operation approval.
