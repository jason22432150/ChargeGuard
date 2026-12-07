# CG-P08-013-R17 — Freshness / anti-rollback design review

Baseline: R16 fad41a1d8f555d244900b4c691b6357e876bccb0; CI #129, run 47789130172, attempt 1, main push, success. BAT-102 remains S28/P5/B2. This is a proposal, not an implementation or an approved architecture.

## Threat and invariants
AC-023: a reopened prepared operation cannot prove that dispatch never occurred from a replayable local checkpoint alone. AC-032: a valid older checkpoint may pass integrity checks. Assume an adversary can restore the entire local store, including its metadata; distinguish this from compromise of the trusted authority itself. No claim against arbitrary privileged code execution.
Bind authority records to provisioned host identity, store identity, epoch, monotonic sequence, operation ID and checkpoint digest. Authenticate requests and responses; a nonce prevents replay of an old response but does not independently prove durable state freshness. Reject unknown identity, epoch mismatch, stale sequence, digest mismatch, or unavailable authority. Do not automatically enroll a replacement store or reset counters. Preserve reviewRequired; no automatic hardware dispatch after ambiguous recovery.

## Candidates
| Candidate | Benefit | Limitation |
|---|---|---|
| Local atomic journal + checksum/HMAC | Crash consistency and integrity | Entire valid state can be restored; not an independent freshness root |
| Keychain / Secure Enclave-backed identity | Potential host binding and key isolation | Key isolation alone is not a durable monotonic counter; macOS API availability and rollback behavior require proof |
| Independent authenticated remote witness with durable compare-and-swap | Can detect local rollback if witness remains outside rollback domain | Network dependency, provisioning, witness backup/rollback and availability; no offline mutation |
| Independent hardware monotonic authority | Potential offline freshness | No verified supported macOS API or hardware baseline; portability and endurance need validation |

Recommendation for owner review: retain local journal for crash consistency; evaluate an optional independent witness as a proof-of-concept only if external infrastructure is acceptable. Otherwise keep fail-closed recovery and blocked acceptance. Do not assume remote witness durability or hardware capability without tests.

## Proposed protocol and crash cuts
Persist local intent, then atomically advance authority to a dispatch-reserved record using expected previous sequence/digest. Confirm durable reservation before dispatch. Reservation is not evidence of execution; after reservation any crash before or after executor invocation is ambiguous and requires review. Persist result and advance authority with evidence digest; acknowledgement alone is not proof of hardware state. Never retry ambiguous mutation automatically. Serialize competing writers at the authority and production service; this proposal does not close AC-033.
Test cuts before intent, after intent/before reservation, after reservation/before invocation, during invocation, after invocation/before result persistence, after result persistence/before authority finalization, and after finalization/before local acknowledgement. Inject lost replies, duplicate requests, reordered responses, witness restart and stale witness restore. Only a positively authenticated current authority record with no reservation and a proven exclusive protocol may support a never-dispatched conclusion; otherwise review. No automatic dispatch on recovery in this design review.

## Acceptance plan
- Restore older valid checkpoint and full local snapshot: reject mutation; no executor call.
- Clone store to another host, replace store ID, change epoch or digest: reject; no silent re-enrollment.
- Disconnect witness, timeout, invalid signature, stale response or ambiguous CAS: deny mutation; preserve review gate.
- Concurrent reservation requests: at most one successful CAS; loser cannot dispatch.
- Every crash cut: assert dispatch count, durable authority state, review gate and absence of automatic replay; use independent executor spy.
- Restore witness itself: demonstrate independent anti-rollback guarantee or explicitly fail acceptance. Test identity/key rotation and recovery under owner authorization.
- Real macOS transport, host identity, OS isolation and production single-writer validation remain separate outstanding evidence.

## Decision gate
Owner must approve trust model, external dependency, provisioning and recovery policy before production changes. R17 is documentation only; no helper, XPC, root, hardware mutation or workflow changes. No new acceptance credit. Next proposed revision R18: verify R17 CI and record owner decision; implement no trust-root changes before approval.
