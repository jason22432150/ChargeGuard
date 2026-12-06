# CG-P08-013-R02 — BAT-102 Session Generation, Authorization Epoch & Recovery Matrix

- Task: CG-P08-013-R02
- Branch: feat/cg-p08-013-r02-bat102-generation-recovery
- Base commit: b60781a2ef01f264c2b23d8b50940c52e19b7467
- Parent task: CG-P08-013-R01 (PR #1, Draft / unmerged)
- Scope: deterministic mock-only session binding, authorization generation and durable recovery regression
- Status: initial implementation committed as a318d05; CI #110 failed during Unit Tests because the new test queried unavailable OfflineWriterDiagnostics fields. R03 fixed the diagnostic-field compile issue, but CI #111 exposed one stale SIGKILL checkpoint-byte assertion; corrected in CG-P08-013-R04.

## Goal

Extend BAT-102 coverage without introducing production transport, peer authentication, service installation, privileged execution or hardware writes. Reuse the existing OfflineSessionManager and OfflineSingleWriterCoordinator; synthetic peer/console evidence exists only inside the XCTest fixture.

## Implemented session and authorization cases

| Coverage | Expected behavior |
|---|---|
| User policy absent | Default deny; no fixture connection or session is opened |
| Peer signing label not allowlisted | Denied before session creation |
| Console observation unknown / none / stale | Denied; cached UID is never reused |
| Console UID differs from peer UID | Denied before session creation |
| Protocol version mismatch | Denied; no fallback |
| PID / audit-session evidence changes | Existing session binding fails closed |
| Authorization epoch changes | Old sessions revoked; prepared work aborts before handoff; new authorization requires fresh session ID and nonce |
| Daemon generation changes | Old sessions invalidated; prepared work aborts before handoff |
| Host identity / generation changes | Old sessions invalidated; prepared work aborts before handoff |
| Power generation changes | Old sessions invalidated; prepared work aborts before handoff |
| Generation changes after dispatch | reviewRequired; late ACK/readback cannot unlock the writer |

The fixture models synthetic evidence only. It does not prove OS code-signing enforcement, real console-session inventory, XPC peer identity, cross-process isolation or cross-UID authorization.

## Durable recovery correction

The existing coordinator persists the dispatched marker before calling its mock executor handoff. Therefore, after a successful checkpoint decode and store-identity validation:

- prepared proves the dispatch marker was not persisted and the executor handoff was not reached. Reopen transitions this record to terminal abortedBeforeDispatch, preserves its request ID against replay, and permits a new request with a fresh session.
- dispatched and acknowledged are ambiguous after restart. They remain reviewRequired, hold the writer, and are never replayed.
- verified and abortedBeforeDispatch remain terminal history.
- If persisting the recovery transition is uncertain, the reopened owner latches a storage fault and remains reviewRequired; it does not dispatch or overwrite uncertain evidence.

This classification depends on the existing invariant that dispatch() persists the dispatched marker before spy.handoff(). It is a mock fixture guarantee only, not a production durability or power-loss guarantee.

## Files changed

- Sources/ChargeGuardHelperCore/OfflineSingleWriterCoordinator.swift: safely terminalize a validated prepared checkpoint during fixture reopen; recovery-write uncertainty latches storage fault.
- Tests/ChargeGuardTests/OfflineDurableTransactionTests.swift: align restart and SIGKILL recovery expectations with the durable dispatch-marker ordering.
- Tests/ChargeGuardTests/BAT102SessionGenerationRecoveryTests.swift: add synthetic identity, console observation, policy epoch, host/daemon/power generation and durable recovery tests.
- docs/CG-P08-013-R01-bat102-fixture-tests.md: record R01 CI #109 evidence.
- README.md: update verified R01 status and index R02.

## Regression coverage and mapping

| BAT-102 acceptance | R02 evidence |
|---|---|
| AC-003 / AC-007 | Default-deny policy and peer allowlist tests |
| AC-004 / AC-005 / AC-006 | UID mismatch, none/unknown/stale console observation tests |
| AC-008 | PID, audit-session, host, daemon, authorization and power generation binding tests |
| AC-022 | Daemon restart invalidates the prior generation |
| AC-023 | Prepared checkpoint becomes abortedBeforeDispatch after validated reopen |
| AC-024 / AC-025 | Dispatched and acknowledged checkpoints remain reviewRequired |
| AC-026 | Existing terminal verified/aborted history and replay regression retained |
| AC-029 / AC-030 / AC-031 | Authorization epoch, host identity and protocol version rejection |
| AC-032 | Existing missing/changed/corrupt/oversized checkpoint regressions retained |
| AC-033 / AC-034 | Existing coordinator serialization and late-evidence quarantine regressions retained and re-run |

R02 does not claim that all 35 BAT-102 acceptance cases are complete. Background-session isolation, concurrent multi-user admission, precise per-session logout, external native-change conflict, and additional event-provenance races remain outstanding.

## Safety boundary

- PeerAuthorization.productionScope() remains denied.
- No production XPC listener, LaunchAgent, LaunchDaemon or privileged Helper is added.
- No root operation, sudo, native target API, SMC/IOKit write or physical battery mutation is performed.
- Synthetic UID/PID/audit-session/signing labels are not OS-authenticated identity.
- OfflineTransactionStore remains a same-user fixture store, not a production journal or anti-rollback boundary.
- Hardware execution remains unauthorized.

## CI and correction history

- Workflow: CG-P01 macOS read-only CI
- CI: #110 / Run ID 47672118271 / Attempt 1
- Commit SHA: a318d05c1f1e5e1a4112969a56e809775b53bd04
- Build: Success
- Unit Tests: Failed at compile time
- Root cause: BAT102SessionGenerationRecoveryTests referenced connections and activeSessions on OfflineWriterDiagnostics; those fields do not exist on that type.
- Correction: CG-P08-013-R03 adds fixture-owned registeredConnectionCount and removes the invalid diagnostic references. No production diagnostics API was expanded.

## Validation

- [ ] Final corrected Swift build and XCTest on macOS CI
- [ ] Existing P08 session, single-writer, durable transaction and recovery-query regression
- [ ] New BAT-102 generation / authorization / recovery tests
- [x] Confirm production XPC / Helper / hardware execution remain disabled

## Next task

CG-P08-013-R05 — BAT-102 Remaining Event, Concurrency & Ownership Regressions

Continue with the uncovered mock-only acceptance cases: background session versus primary console user, concurrent admission/busy behavior, per-session logout semantics, external-change conflict, event provenance and deterministic revoke/dispatch ordering. Keep all production authorization and hardware execution denied.


## Final R04 verification

- CI #112 / Run ID 47672754494 / Attempt 1 / Success
- Commit: 24702538f6a8eafdd390dd87f9268efa980656d7
- Swift Build, 582 Unit Tests, Mock/read-only smoke tests and P02–P07 regression steps all passed.
