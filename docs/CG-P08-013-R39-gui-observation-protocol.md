# CG-P08-013-R39 — bounded macOS GUI observation protocol

Status: proposed test protocol, not executed. Baseline R38 `44cf6dad81674cc352a59904db844766f865d33c`. CI #151, Run ID 47983920817, Attempt 1, Job ID 147199590422, main push: 62 steps, 627 XCTest methods, 41 BAT-102 fixture methods, 20 NativeConsoleObservationTests, zero failures. Checked-out SHA and the three R38 methods verified in runner logs. Runner image macos-15-arm64, Swift 6.1.2, Xcode 16.4. This is not macOS 13 or Intel runtime evidence.

## 1. Scope and gates

Extend [R27–R38](CG-P08-013-R27-macos-peer-session-feasibility.md) and [BAT-102 contract](CG-P08-012-R03-bat102-multi-user-session-contract.md). Investigate AC-008/017 observation feasibility, not actual peer authentication. No approval to change production architecture, authorize requests, install services, enable a Helper, use sudo/root, modify battery settings or exercise any native executor. AC-023/032 require a separate approved freshness authority; the GUI probe cannot resolve them. AC-030/033/035 and independent executor evidence remain separate.

- Before any live scenario, owner must approve the specific test machine, OS, use of two disposable standard GUI accounts, and any login, switch, logout or sleep actions. Prefer isolated macOS VM for session-only behavior; record virtualization, and do not generalize VM results to physical hardware. An existing supported disposable test environment is preferred; account creation/deletion, VM snapshot/restore, changing FUS settings and forced logout are outside this approval until explicitly authorized. Do not use a daily-use account or unattended runner for GUI actions.
- Before execution, review exact probe source and binary provenance; a standalone unprivileged probe must import only needed public system frameworks, with no ChargeGuard control modules, XPC/Helper registration, private API, device write, network, autostart or credential access. Record build commit and binary SHA-256. No production service tests.
- Keep Swift tools 5.9 and macOS 13 minimum; actual supported SDK and runtime availability must be checked. Compile on current CI; collect runtime observations independently on macOS 13 and newer, Apple Silicon and Intel where available. Unavailable combinations remain untested, not failed or passed.
- Use foreground, bounded runs only, default maximum observation window 120 seconds, bounded event count 1024, explicit stop and cleanup. These are proposed diagnostic limits, not a production freshness timeout. Separate sleep/wake window requires an awake-time bound plus an independent operator deadline and manual termination after wake if needed; do not claim a suspended process can enforce elapsed wall time while asleep. No background services. No automatic restore.
- A missing precondition or an inability to perform a scenario safely yields NOT_RUN; do not emulate it and call it native evidence.

## 2. Independent ground truth and redacted traces

Use two independently produced records, joined by a random per-run correlation label and numbered scenario/step IDs; the operator worksheet must not be derived from the observer output. A and B are temporary aliases, not actual usernames. The operator records before/after GUI action, approximate elapsed-time window, active console or unknown, and whether each session is independently confirmed logged in/logged out/unknown (e.g. user can return to an existing session without assuming a new login is a resume). Do not assume that a lock screen is logout or that password prompt proves a new session. If the GUI cannot independently establish a fact, record unknown. No screenshots or recording of passwords.

Observer records only run ID, case/step correlation if available, strictly increasing local sequence, observer instance alias, monotonic relative time, event type (start, subscription-ready, hint, snapshot, detected gap, invalidation, stop, cleanup outcome), console alias A/B/other/unknown, diagnostic generation or unavailable, read/cleanup status and truncation marker. Map disposable UID to alias locally, discard raw UID/name and never expose PID, audit token/session IDs, host identifiers, user paths, credentials or arbitrary notification payload. Do not export raw system logs. No identity-bearing identifiers in stdout/stderr. Optional saved redacted trace only with owner consent; private owner-controlled location, no shared writable evidence path, no automatic upload. Record OS version/build, architecture, SDK, VM/physical class and binary digest separately; omit serial number or hostname. A/B records from different processes have independent clocks/sequence spaces; compare operator-marked windows rather than inventing global order. Use missing/truncated record as inconclusive. Do not treat an operator report as trusted production authentication.

## 3. Scenario matrix

Each scenario is a separate approved bounded observation window. Suggested repeat count: three completed attempts per feasible case/platform (not statistical proof of event completeness). Record all attempts including failures; never discard inconvenient traces. Start with a stable positive control. After each case, stop/cleanup, compare independent logs, record outcome before the next. No production mutation requests are sent.

| ID | Operator action / independent truth | Diagnostic expectation and evidence boundary |
|---|---|---|
| GUI-01 | A active and stable | Subscription ready, known A sample if visible, clean stop. Unknown is safe but inconclusive for positive control. |
| GUI-02 | A to B via normal FUS, confirm A remains logged in if independently possible | Record actual hint/snapshot order, invalidate old evidence on received hint; do not label A logged out. |
| GUI-03 | B to A, including rapid A→B→A in separate attempt | Record whether hints are missing/coalesced and whether same UID recurs. A delivered hint invalidates old evidence even if sampled UID matches; silence is not proof of no switch. |
| GUI-04 | Lock screen or login-window observation, independently distinguish state | Record observed alias or unknown; never infer logout from lock or console snapshot alone. |
| GUI-05 | Background B logout while A remains active, only if an approved safe native mechanism exists | Require independent proof of exact B session exit and unchanged A; do not use force-kill, root or invented events. If not safely reproducible, NOT_RUN; AC-017 stays P. |
| GUI-06 | Active disposable user logs out | Observer may be terminated; preserve explicit evidence gap. Do not assume observer survived or that all sessions are gone. Reopen a fresh probe only after approved login. |
| GUI-07 | Approved sleep/wake with no unsaved work | Compare independently recorded sleep/wake windows, old evidence invalidated on observed wake/gap; record inability to observe while suspended. No claim about absolute freshness. |
| GUI-08 | Graceful stop and restart of diagnostic observer in the same GUI account | New instance label and fresh sample; old local evidence not usable even when console alias/counter repeat. Not a daemon crash or persistent rollback test. |
| GUI-09 | Deliberately stop only the diagnostic observer during an approved transition, then restart | Known observation gap; fresh baseline required. This is a controlled known interruption, not proof of detecting silent notification loss. |
| GUI-10 | Normal probe stop with no user transition | Verify subscription removal/source invalidation and bounded resource cleanup; no remaining process or service. No OS fault injection. |

If the observer runs in A and is suspended/terminated by FUS/logout, record that fact and the gap; do not silently move it to B, use a privileged service, or claim machine-wide coverage. A second independently launched observer is a separately approved run with a separate trace. If no operator can independently confirm background session status, GUI-05 stays unverified.

## 4. Evaluation and stop criteria

- Record separately: EXECUTED_OBSERVED (actual trace supports the stated narrow observation), EXECUTED_INCONCLUSIVE (unknown/missing ground truth/trace), EXECUTED_FAILED (diagnostic contract violation), NOT_RUN (precondition or approval absent). These are per-attempt outcomes, not BAT-102 S/P/B labels.
- Compare operator action windows to trace order, report missing/extra/coalesced hints and snapshot alias mismatches, do not infer a one-to-one mapping. No missed hint can be converted to a verified logout. Old evidence after known gap, transition or restart must be rejected in the diagnostic model; a same-alias fresh sample is not an authenticated session. If actual events are missed silently, record inability to establish continuity and maintain denied.
- Immediate stop for unexpected permission prompt, request for elevation, system instability, privacy leak, unbounded output, unapproved account/action, mutation attempt, cleanup failure or loss of operator control. Stop via normal foreground cancellation/termination, report cleanup status, do not restart automatically. If probe fails to exit, terminate only that identified test process with owner approval; do not kill system services. Do not remove accounts or restore VM state automatically. Keep sensitive output local and do not submit it; delete/redact with owner approval.
- No native dispatch/restore entry point in the planned standalone probe. Source/dependency inspection and no-write design support scope isolation, not independent executor-spy evidence for the actual product. An actual control attempt is prohibited, not an acceptance action.
- Evidence package: redacted trace + separately completed worksheet + source/binary provenance + environment + outcome and limitations; reviewer confirms correspondence. Missing evidence keeps the case unverified. Retain S28/P5/B2. AC-008/017 stay P regardless of successful observational trials until production peer binding and exact session revocation are independently proven. AC-023/032 stay B. Other partial cases remain unchanged.

## 5. Operator worksheet (blank, no claimed execution)

| Field | Value to fill after approval/execution |
|---|---|
| Case / attempt / correlation label | NOT_RUN |
| Approved environment / OS build / architecture / VM class | NOT_RUN |
| Build commit / binary digest / SDK | NOT_RUN |
| Observer window / bound / cleanup | NOT_RUN |
| Step and independent before/after action windows | NOT_RUN |
| Independently confirmed A/B state, console alias or unknown | NOT_RUN |
| Missing/coalesced hints, observation gaps and alias comparison | NOT_RUN |
| Outcome / stop reason / redacted trace reference | NOT_RUN |

## 6. Next

R40: after R39 CI, review and implement a minimal standalone bounded diagnostic probe under a development/test-only path with no production dependencies, strict redaction, explicit cancellation and cleanup, and compile/fixture checks. If it cannot meet those boundaries, document the limitation instead. Do not execute GUI scenarios or change accounts without separate owner approval. No need to choose a production trust root for this preparatory work.


## R40 — standalone development probe implementation

R39 commit `8eb1883c840455baffaf8f2a0cd81eb6caf649d1`, CI #152 / Run ID `48003540702` / Attempt 1 / Job ID `147264161199`: main push, build-test succeeded; 62 steps, 627 XCTest methods, 41 BAT-102 fixture methods, 20 NativeConsoleObservationTests, zero failures. Actual runner logs confirm the checkout SHA.

The standalone source is [scripts/dev/console-observer.swift](../scripts/dev/console-observer.swift). It is outside Package.swift product targets; imports only public system frameworks and has no production modules or mutation entry point. The existing XCTest suite compiles it for macOS 13 deployment target on the runner architecture and runs only offline self-test and invalid-argument checks. CI does not execute live observation. No workflow changes.

Candidate interface (not approval or instruction to execute live): --observe RUN_UUID GUI-XX UID_A UID_B SECONDS, explicit foreground unprivileged TTY; 1–120 seconds. No arguments are echoed. The console key subscription is established before sampling; delivered hints invalidate the prior generation and trigger a reread. Trace records are limited to 1024 including terminal records; fixed aliases, UUID correlation and relative time only. SIGINT/SIGTERM requests cancellation on a separate queue; the loop checks between bounded waits. Cleanup removes and invalidates its own source and clears its subscription. Trace is buffered and emitted as JSONL after cleanup; no files or network inside the probe. An operator-approved private output destination and separate deadline are needed; blocked stdout, logout, forced termination or suspension can prevent complete output. The probe does not independently observe wake or background logout; sleep/wake and silent gaps need operator corroboration. No guarantee of continuity, callback delivery, generation authenticity or atomic concurrent observation. GUI-01–10 remain NOT_RUN. R40 compile/self-test CI pending; review exact code, redaction and cancellation limitations before any live approval.

Next R41: verify R40 CI and named standalone test, then audit the diagnostic trace and stop/failure paths against this protocol, including actual wake/gap limitations and reviewable build provenance. No GUI actions, account changes, privilege or hardware writes without separate approval.

## R41 — standalone probe compilation repair

R40 commit `b9708545b17813c13f3ac9686fd128d839e25bde`, CI #153 / Run ID `48005864815` / Attempt 1 / Job ID `147271799067`: main push, Build succeeded; Unit tests failed, 628 XCTest methods executed with 1 failure. The standalone probe compiler failed in testStandaloneProbeCompilesAndOfflineSelfTests. Actual diagnostics: lines 259/269 inferred top-level constants exposed private Cancellation/Trace types; line 139 ambiguous clock() against Darwin.clock(). Later required CI checks were skipped, so R40 is not verified and its self-test did not run.

R41 moves the executable entry-point logic into a private main() function, keeping implementation types local without widening visibility, and renames the monotonic uptime helper and every call to monotonicUptime(). No intended change to observation, cancellation, data collection, output, tests, deployment target or permissions. Existing compile and offline self-test gate remains mandatory. No live GUI observation or hardware action executed. The broader evidence/termination/provenance review is deferred until this repair's own CI and named test pass. R41 CI pending. S28/P5/B2 unchanged.

Next CG-P08-013-R42: verify R41 CI and standalone self-test, then resume the deferred evidence/termination/provenance review. If CI fails, repair the same task before proceeding.

## R42 — diagnostic candidate safety review and clock hardening

R41 commit `3aa6bb1f6497c5cd00fc7c58062329b781c98a90`, CI #154 / Run ID `48010373345` / Attempt 1 / Job ID `147286558907`: main push, build-test succeeded. Actual log confirms exact SHA, 62 steps, 628 XCTest methods, 41 BAT-102 fixture methods, zero failures, and testStandaloneProbeCompilesAndOfflineSelfTests passed. Runner macos-15-arm64, Swift 6.1.2, Xcode 16.4; deployment target 13, not runtime verification of 13 or Intel.

Source review found that elapsed-clock rollback between emitted rows was not checked during idle waits, and a delivered hint at cancellation/deadline could be lost behind a normal stop marker. R42 checks clock samples before and after native reads/run-loop waits, latches generation unavailable on nonfinite/backward clock, and reports an observed pending hint at the stop boundary as a gap with failure rather than taking an out-of-window sample. Added offline clock tests; existing gates retained. The XCTest explicitly provides non-TTY stdin and tests syntactically valid observe arguments being rejected before subscription. It also prints source and compiled binary SHA-256 and target; these are CI provenance observations, not a signature, reproducible-build guarantee or proof of a future operator binary. The temporary binary is removed as before. No approved live GUI action occurred.

Remaining review findings: raw disposable UID arguments are not emitted in traces but may be visible to local process inspection or shell history; use no real account UID until a private input interface is reviewed and implemented. The TTY gate is not proof of a graphical session or an operator's approval. Buffered output can be lost on logout or forced exit and blocking stdout may prevent timely termination after cleanup; SIGINT/SIGTERM are handled cooperatively, not a hard watchdog. No independent wake notification, session inventory or exact background logout detection; silent event loss and coalescing cannot establish continuity. A nonzero exit, missing terminal record or ambiguous trace cannot be treated as successful evidence. Source review and fixture checks do not establish real cleanup, actual delivery, privilege isolation of a production service or independent executor evidence. Live observation remains unapproved. No production source, workflow, hardware, service or privilege changes. S28/P5/B2 unchanged. R42 CI pending.

Next CG-P08-013-R43: verify R42 CI including standalone compile/self-test, non-TTY rejection and digest log; address the raw UID argument exposure using a bounded private input design and review output termination. Keep GUI scenarios NOT_RUN and production control denied.
