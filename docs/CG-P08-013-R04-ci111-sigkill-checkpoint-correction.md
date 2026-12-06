# CG-P08-013-R04 — BAT-102 SIGKILL Recovery Checkpoint Assertion Correction

- Task: CG-P08-013-R04
- Revision of: CG-P08-013-R02
- Branch: feat/cg-p08-013-r02-bat102-generation-recovery
- Parent commit: e9fe364a8cd7e3c955f9ebfda90711e6230a0084
- PR: #2 (stacked on PR #1; Draft / unmerged)
- Status: test correction verified — CG-P01 macOS read-only CI #112 / Run ID 47672754494 / Attempt 1 / Success.

## CI failure evidence

- Workflow: CG-P01 macOS read-only CI
- Run: #111
- Run ID: 47672481048
- Attempt: 1
- Commit SHA: e9fe364a8cd7e3c955f9ebfda90711e6230a0084
- Build: Success
- New BAT102SessionGenerationRecoveryTests: 10 passed
- Full Unit Tests: 582 executed, 1 failed

## Root cause

OfflineDurableTransactionTests.testSubprocessSIGKILLAtFourDurableCuts still asserted that the durable checkpoint bytes must remain unchanged after reopening every crash cut.

That expectation is no longer correct for the prepared cut: the recovery code correctly commits the terminal abortedBeforeDispatch transition. The journal therefore grows from 427 to 437 bytes. This was a stale test assertion, not a recovery-state defect.

## Correction

- For prepared, assert that the reopened checkpoint differs from the pre-recovery bytes and contains the abortedBeforeDispatch phase.
- For dispatched and acknowledged, retain the byte-for-byte unchanged assertion and reviewRequired quarantine.
- For verified, retain the byte-for-byte unchanged assertion and terminal verified state.
- Do not weaken crash recovery, replay protection, fault injection or execution-denial checks.

## CI #112 evidence

- Commit SHA: 24702538f6a8eafdd390dd87f9268efa980656d7
- Build: Success
- Unit Tests: Success (582 tests)
- Mock / read-only smoke tests: Success
- P02–P07 required regression steps: Success
- Workflow conclusion: Success

## Validation

- [x] Swift build
- [x] Full Unit Tests
- [x] Offline durable transaction crash/reopen and fault-injection regression
- [x] Full CG-P01 macOS read-only CI workflow
- [x] Confirm production XPC / Helper / hardware execution remain disabled

## Safety boundary

No production XPC, LaunchAgent, LaunchDaemon, privileged Helper, root operation, real console-user query, SMC/IOKit write or physical battery operation is introduced. All identity and authorization evidence remains synthetic and mock-only.

## Next task

CG-P08-013-R06 — BAT-102 Remaining Event, Concurrency & Ownership Regressions

Continue with background-session isolation, concurrent admission/busy behavior, per-session logout semantics, external-change conflict, event provenance and deterministic revoke/dispatch ordering. Keep production authorization and hardware execution denied.
