# CG-P08-013-R01 — BAT-102 Mock Multi-user Session Tests

- Task: CG-P08-013-R01
- Branch: `feat/cg-p08-013-r01-bat102-fixture-tests`
- Base commit: `628506239cfd5a5bb62632ca13687484a2512354`
- Scope: first implementation batch of BAT-102 mock-only regression tests
- Status: implementation and CI verification complete — CG-P01 macOS read-only CI #109 / Run ID 47667091606 / Attempt 1 / Success; PR #1 remains Draft and unmerged.

## Goal

Compose the existing `OfflineSingleWriterCoordinator` and `OfflineSessionManager` in an isolated XCTest fixture. Do not duplicate session management or introduce a production service.

## Files

- `Tests/ChargeGuardTests/BAT102MultiUserSessionTests.swift`: deterministic same-process fixture event harness and BAT-102 integration tests.

## Implemented cases

| Test | Coverage |
|---|---|
| Machine-wide target / per-user preference | A and B observe one shared target; UI preferences remain keyed per user |
| Fast User Switching | Revokes old session; new user receives a fresh session ID and nonce |
| Switch before dispatch | Operation is aborted before mock handoff |
| Switch after dispatch | Operation is quarantined as reviewRequired; late evidence cannot release writer |
| Sleep / wake | Injected lifecycle events invalidate old session; verified machine target remains unchanged |
| Logout | Does not automatically restore a verified machine-wide target |

## Fixture boundary

The harness uses synthetic UIDs, injected console/lifecycle events and the existing in-process mock coordinator. It does not query the real console user, create real macOS login sessions, authenticate XPC peers, install launchd services, invoke privileged operations, or write to battery hardware.

Every fixture exposes `simulated == true`, `productionPeerAuthenticated == false`, and `hardwareExecutionAuthorized == false`.

This is not evidence of cross-process or cross-UID production isolation. The coordinator's `revokeAll()` models conservative global invalidation, not a production console-session observer.

## Validation

- [x] Swift build and XCTest on macOS CI — CI #109 passed
- [x] Existing P08 offline session, single-writer and durable transaction regression
- [x] New BAT-102 integration tests
- [x] Confirm production XPC / Helper / hardware execution remain disabled

## Remaining BAT-102 work

This is the first test batch, not all 35 acceptance cases. Follow-up work must cover trusted event provenance, unknown/stale console observations, user authorization policy, daemon generation/restart recovery, durable journal crash cuts, per-session logout semantics and revoke/dispatch races without overstating fixture guarantees.

## CI evidence

- Workflow: CG-P01 macOS read-only CI
- Run: #109
- Run ID: 47667091606
- Attempt: 1
- Commit: b60781a2ef01f264c2b23d8b50940c52e19b7467
- Result: Success
- PR: #1, Draft / unmerged

## Next task

**CG-P08-013-R02 — BAT-102 Session Generation, Authorization Epoch and Recovery Matrix**

Extend deterministic fixture coverage for generation changes, default-deny user policy, stale/unknown observations, restart recovery and fail-closed journal states. Keep production peer authentication and hardware execution denied.
