# CG-P08-013-R05 — BAT-102 Remaining Ownership & External Change Tests

- Task: CG-P08-013-R05
- Branch: feat/cg-p08-013-r05-bat102-remaining-ownership
- Base commit: 24702538f6a8eafdd390dd87f9268efa980656d7
- Parent: CG-P08-013-R04 (CI #112 Success)
- PR: #3 (stacked on PR #2; Draft / unmerged)
- Status: implementation committed; CI verification pending

## Goal

Complete additional BAT-102 mock-only ownership and event regressions without adding production transport or native hardware access.

## Implemented cases

| BAT-102 acceptance | Test / expected result |
|---|---|
| AC-010 | A background session with stale console generation cannot mutate after B becomes primary console user |
| AC-012 | B cannot use A's session ID or nonce; a host-wide request ID already admitted by A remains replay-protected |
| AC-017 | Closing A's background connection does not abort B's in-flight operation; stale A requests close only A's own connection |
| AC-028 | External native target change before independent readback yields reviewRequired; external value is preserved and verified target is not advanced |
| AC-035 | Reconnect requires a new session/nonce; old request ID is not automatically replayed |

The R02 generation fixture previously used revokeAll() when a stale session attempted mutation. R05 narrows this to coordinator.close(session.connection), so a stale background peer cannot revoke a newer primary user's session. Global revocation remains reserved for actual host/console/authorization generation events.

## Existing regression coverage reused

The following acceptance cases are already exercised by existing coordinator and multi-user tests and are retained in the full CI run:

- AC-001 / AC-002: BAT102MultiUserSessionTests machine-wide target and per-user UI preference separation.
- AC-009 / AC-011: fast-user-switch revocation and fresh session/nonce handshake.
- AC-013 / AC-014: OfflineSingleWriterCoordinatorTests.testExplicitOptInAndTwoConnectionsSingleWriter and testConcurrentPrepareOnlyOneWinner; busy is not queued.
- AC-016 / AC-020 / AC-021: post-dispatch reviewRequired and sleep/wake invalidation.
- AC-018 / AC-026: logout does not restore a verified machine-wide target; terminal history remains terminal.
- AC-027: OfflineSingleWriterCoordinatorTests.testReadbackMismatchAndFailedAckLatchReview.
- AC-033: OfflineSingleWriterCoordinatorTests.testConcurrentRevokeAndDispatchNeverDispatchTwice.
- AC-034: late ACK/readback cannot unlock reviewRequired.

R05 does not claim all 35 BAT-102 acceptance cases are complete. Remaining work includes precise non-primary audit-session logout event provenance, fuller concurrent multi-user event combinations, UI restart/reconnect integration at the app boundary, and production-only requirements that remain blocked by authorization.

## Files changed

- Tests/ChargeGuardTests/BAT102SessionGenerationRecoveryTests.swift: stale session rejection closes only the stale connection; add background-user isolation, per-session close and cross-user replay tests.
- Tests/ChargeGuardTests/BAT102ExternalNativeChangeTests.swift: add external native change/readback conflict regression.
- docs/CG-P08-013-R02-bat102-generation-recovery.md: record R04 CI #112 success and update next task.
- docs/CG-P08-013-R03-ci110-fixture-diagnostics-correction.md: record R04 CI #112 success.
- docs/CG-P08-013-R04-ci111-sigkill-checkpoint-correction.md: record CI #112 success.
- README.md: update verified R04 status and index R05.

## Safety boundary

- All peer identity, console UID and event evidence remains synthetic.
- No production XPC listener, LaunchAgent, LaunchDaemon, privileged Helper, root operation or OS console-session query is added.
- No SMC/IOKit/native target write, rollback, retry or physical battery operation is performed.
- External-change tests only drive the mock readback conflict path.
- Production authorization and hardware execution remain denied.

## Validation

- [ ] Swift build and XCTest on macOS CI
- [ ] BAT-102 multi-user ownership and cross-user replay tests
- [ ] External native change / readback conflict test
- [ ] Existing P08 single-writer concurrency, revoke/dispatch race and durable recovery regressions
- [ ] Confirm production XPC / Helper / hardware execution remain disabled

## Next task

CG-P08-013-R06 — BAT-102 Remaining Event Provenance & App Reconnect Regressions

Continue with exact non-primary audit-session logout provenance, UI restart/reconnect no-resend behavior at the app boundary, and the remaining event-ordering combinations. Keep production transport, privileged service and hardware execution denied.
