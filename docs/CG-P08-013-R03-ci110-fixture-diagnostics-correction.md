# CG-P08-013-R03 — BAT-102 CI #110 Fixture Diagnostics Correction

- Task: CG-P08-013-R03
- Revision of: CG-P08-013-R02
- Branch: feat/cg-p08-013-r02-bat102-generation-recovery
- Parent commit: a318d05c1f1e5e1a4112969a56e809775b53bd04
- PR: #2 (stacked on PR #1; Draft / unmerged)
- Status: diagnostic-field correction compiled and all 10 new BAT-102 tests passed, but CI #111 found one stale durable SIGKILL checkpoint assertion; corrected in CG-P08-013-R04.

## CI failure evidence

- Workflow: CG-P01 macOS read-only CI
- Run: #110
- Run ID: 47672118271
- Attempt: 1
- Commit SHA: a318d05c1f1e5e1a4112969a56e809775b53bd04
- Build: Success
- Unit Tests: Failed during Swift compilation

## Root cause

BAT102SessionGenerationRecoveryTests incorrectly read connections and activeSessions from OfflineWriterDiagnostics. Those members belong to OfflineSessionDiagnostics and are not exposed by OfflineSingleWriterCoordinator.diagnostics().

This was a test-fixture API mismatch. The coordinator implementation and durable recovery logic compiled successfully; the failure did not indicate a runtime session or transaction-state defect.

## Correction

- Add fixture-owned registeredConnectionCount.
- Increment it only after the synthetic fixture successfully calls coordinator.register().
- Use that counter to assert that denied authorization / peer / console observations do not create a fixture connection.
- Keep OfflineWriterDiagnostics and production diagnostic interfaces unchanged.
- Preserve the original task implementation and recovery behavior; no test is deleted or weakened.

## CI #111 result

- Workflow: CG-P01 macOS read-only CI
- Run: #111 / Run ID 47672481048 / Attempt 1
- Commit SHA: e9fe364a8cd7e3c955f9ebfda90711e6230a0084
- Build: Success
- BAT102SessionGenerationRecoveryTests: 10 passed
- Full Unit Tests: 582 executed, 1 failed
- Failure: OfflineDurableTransactionTests.testSubprocessSIGKILLAtFourDurableCuts, line 380
- Root cause: the test still required the checkpoint bytes to remain identical after a prepared-cut restart. Recovery correctly rewrote prepared to abortedBeforeDispatch, so the byte count changed from 427 to 437.
- Correction: R04 asserts the rewritten terminal checkpoint for prepared, while dispatched/acknowledged/verified retain byte-for-byte expectations.

## R04 validation result

- CI: #112 / Run ID 47672754494 / Attempt 1 / Success
- Commit SHA: 24702538f6a8eafdd390dd87f9268efa980656d7
- Swift Build: Success
- Unit Tests: Success (582 tests)
- Mock / read-only smoke and P02–P07 regression: Success

- [x] R04 Swift build
- [x] Unit tests, including BAT102SessionGenerationRecoveryTests
- [x] OfflineDurableTransactionTests crash/reopen and fault-injection regression
- [x] Full CG-P01 macOS read-only CI workflow
- [x] Confirm production XPC / Helper / hardware execution remain disabled

## Safety boundary

No production XPC, LaunchAgent, LaunchDaemon, privileged Helper, root operation, real console-user query, SMC/IOKit write or physical battery operation is introduced. All identity and authorization evidence remains synthetic and mock-only.

## Next task

CG-P08-013-R06 — BAT-102 Remaining Event, Concurrency & Ownership Regressions

Continue with background-session isolation, concurrent admission/busy behavior, per-session logout semantics, external-change conflict, event provenance and deterministic revoke/dispatch ordering. Keep production authorization and hardware execution denied.
