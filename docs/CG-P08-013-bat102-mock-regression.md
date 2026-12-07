# CG-P08-013 — BAT-102 Mock Multi-user Regression

日期：2026-12-07（台灣時間）

## R01 evidence
CG-P08-013-R01 commit `5bb16a7722ce8af9fff97e113d7c3b1bfc2efd57`；CI #114 / Run ID 47676011723 / Job ID 146165873100 / success。已讀取實際 job log：62 steps success，575 XCTest methods、0 failures；BAT102MultiUserFixtureTests 9 methods 全部成功。Run Attempt 未由 connector 提供，不推定。

## R02 scope
新增 5 XCTest methods（合計 14），涵蓋 sleep 前後、wake fresh console、精確 synthetic audit logout、verified revision 保持、disconnect/reconnect。使用既有 offline coordinator；只修改 test target，不變更 production API、權限或 CI。Full swift test 自動發現測試。R02 commit `3ef96e5656e95c63eba6cd3b9ec59d8d9960d803`；CI #115 / Run ID 47678212121 / Job ID 146172861706 / success；實際 log：62 steps success、580 XCTest methods、0 failures，14 BAT-102 methods 全數成功。Run Attempt 未提供。

## Acceptance tracking
本表為 mock scenario coverage，不是 production acceptance；R01～R04 已有對應成功 CI；R05 逐項審查見下方。即使測試通過，仍需逐項核對原規格的全域 assertions。

| Cases | Coverage | Evidence |
|---|---|---|
| 001–007, 009–012, 014–016, 018, 027, 029, 034 | R01 scenario regression | CI #114 |
| 008 | 部分：UID/PID/audit/console，R03 補 host/service/version binding；仍非 OS identity，CI #116 通過 | CI #114/#116 |
| 019–021 | R02 sleep/wake scenario | CI #115 |
| 017 | 部分：精確 audit logout，非真實 FUS background session | CI #115 |
| 026 | 部分：logout/sleep，R04 新增 terminal history across reopen，current target 仍 unknown | CI #115 / CI #117 |
| 035 | 部分：disconnect/reconnect，R04 新增 fresh owner recovery lookup，未做真實 UI process restart | CI #115 / CI #117 |
| 013, 033 | 部分：R03 concurrent callers / serialized test gate，非真正 OS 跨 UID | CI #116 |
| 022 | 部分：R03 synthetic service generation，R04 新增 fresh owner / durable reopen | CI #116 / CI #117 |
| 030 | 部分：R03 synthetic host mismatch，未驗證 journal migration | CI #116 |
| 031 | R03 protocol/service version rejection | CI #116 |
| 023 | 部分：prepared reopen 保守 review，不具 freshness 證據，未開放 abort | CI #117 |
| 024–025 | R04 durable reopen 後新使用者拒絕、read-only recovery、無重播 | CI #117 |
| 028 | R04 synthetic external conflict latch，非 native observation | CI #117 |
| 032 | 部分：live missing/corrupt/older bytes fault、missing/corrupt reopen denied；valid rollback reopen 仍不可偵測 | CI #117 |

注意 R01 busy case 是同 synthetic peer 的兩條 connection，不能稱為兩個獨立 process。UI preference 與 target revision 為測試層 in-memory model，不是正式跨 UID privacy 或 durable target proof。睡眠與喚醒由 fixture driver 注入，不呼叫 OS。既有 P08-011 對 durable reopen/race 的證據可供後續重用，但不自動算為 BAT-102 完成。特別是現有 coordinator reopen 遇到 prepared 記錄一律 reviewRequired，與 BAT102-AC-023 可證明未 dispatch 時 abort 的條件存在缺口；不可在未證明 durable evidence 前放寬該行為。

## R03 scope
新增 5 XCTest methods，合計 19。Host identity/generation mismatch 採 fail-closed latch，不採用外來 Host。Service restart 為 synthetic generation event，不是 durable restart；版本只接受 v2。競態使用 concurrentPerform + test-only NSLock 序列化兩個 event caller，依事件順序檢查 abort/admission 或 review，並不代表 production race/跨 UID 安全。未變更 production source 或 workflow。R03 commit `eb8404ab0c0835be9b23e35ad31f6f884eb322c7`；CI #116 / Run ID 47680488487 / Job ID 146180152877 / success；實際 log：62 steps success、585 XCTest methods、0 failures，19 BAT-102 methods 全數成功。Run Attempt 未提供。

## R04 scope
新增 4 XCTest methods（合計 23），重用真實 OfflineTransactionStore（current UID temporary fixture）與 fresh coordinator object；測試 prepared/dispatched/acknowledged reopen、terminal history、外部 target conflict、journal missing/corrupt/older valid checkpoint。Recovery 以既有 owner object capability 查詢，不等於 OS user authentication。Reopen 不重建 token、不重播、不寫 checkpoint；當前 target 預設 unknown，history 不等於獨立 readback。Synthetic conflict 在 test harness latch，禁止 mutation、晚到證據不解除 gate，不建立 native observer。未改 production source 或 CI workflow。R04 commit `7c34b987350018c58b31e501be7b940e46307dfd`；CI #117 / Run ID 47723708534 / Job ID 146317008072 / success；實際 log：62 steps success、589 XCTest methods、0 failures，23 BAT-102 methods 全數成功。Run Attempt 未提供。
### AC-023 / AC-032 limits
Prepared checkpoint 本身不證明 freshness，故保留 reviewRequired，不能標成 AC-023 完成。Live owner 可辨識 bytes 變化；有效舊 checkpoint 在 owner teardown 後仍可能被接受，新增 regression 明確記錄此限制（不嘗試 mutation）。Checksum 不是 anti-rollback。此輪不導入 production store、witness 或 root。AC-032 freshness 子條件尚未完成。
## R05 review
[逐項 35 cases 與全域 assertions 整合安全審查](CG-P08-013-R05-integration-review.md)。依保守證據分類：S=22、P=11、B=2；不是功能完成率。P08-013 尚未結案，正式 XPC、Helper、root 與 hardware execution 維持 denied。R05 commit `58b2e6ff18a43cba3987e3f5c442844fa8fede8e`；CI #118 / Run ID 47727213355 / Job ID 146328141192 / success；實際 log：62 steps success、589 XCTest methods、0 failures，BAT102 suite success。Run Attempt 未提供。

## R06 scope
新增 5 XCTest methods（累計 28），修改原 shared revision/preference 測試，移除任意 peer 的 preference getter/setter，改用 caller + session + subject UID 檢查。測試用 active mutation session 作為 synthetic private-data capability，並非正式 UI 權限設計；trusted test driver 仍可見 Session.grant，未實作 OS secret isolation。wrongNonce/wrongSession 等底層 session invalidation 同步清除 fixture handle，避免殘留 private capability。未改 runtime/CI。
- AC-002: testPrivatePreferencesDenyForeignAndRevokedCapabilities，驗證 foreign subject/peer、revoked session 與雙向資料不被覆蓋。
- AC-012: testOldNonceCannotAuthenticateNewUserAndRevokesCapability、testDuplicateRequestAndOutOfOrderSequenceNeverDispatch，測 isolated nonce、request ID、stale/gap/large sequence 與正確下一序號。
- AC-018/029: testConsoleLossOrEpochChangeRevokesAllActiveHandles，3 active handles，包含 UID policy set unchanged 的 epoch bump。
- AC-013: testConcurrentDifferentUIDAdmissionOnlyConsoleUserAccepted，16 rounds concurrent callers 經 test-only gate；固定 console A，B denied，exact one admitted；非 OS 跨 UID 或 production lock。
R06 commit `e1d42cac445ec23c5b80fc4c63937fd8e355d557`；CI #119 / Run ID 47728954950 / Attempt 1 / Job ID 146333616559 成功。實際 macOS job log：BAT102 28 tests、全套 594 XCTest methods，均 0 failures。R05 分類 S22/P11/B2 尚未重新逐項判定。AC-023/032 freshness、防回滾及正式 secret isolation 仍未解決。
## R07 scope — CI verified
新增 3 XCTest methods（BAT-102 累計 31），僅修改測試層及文件，不改 production source、CI workflow 或真實硬體。
- AC-030：testDurableJournalRejectsWrongStoreIDAndSyntheticForeignHost。OfflineTransactionStore 實際拒絕不符 storeID 的 reopen；test driver 額外提供 journalOrigin，比對 foreign Host ID/generation 並拒絕 synthetic session；checkpoint bytes 不變。**journalOrigin 未寫入 journal**，沒有 OS 可信來源，不能視為正式跨 Host journal migration 防護。
- AC-028：testIndependentTargetOracleBlocksAdmissionAndPreparedDispatch、testIndependentTargetOracleQuarantinesLateReadback。獨立 test-only oracle 提供 target snapshot/generation；在 open、prepare、dispatch、ACK、confirm、target read 時重新比較；外部變更觸發 latch，封鎖後續 admission/dispatch，保留 reviewRequired，不自動重試、恢復或發布 cached target。不是 native observer 或真實跨程式偵測。
- AC-023/032 的 freshness/anti-rollback 仍受阻。checksum、storeID、測試來源參數都不足以建立信任根；prepared reopen 仍 reviewRequired，valid old checkpoint reopen 風險存在。
- R07 commit `97bd6c30c3e5c46637932c2fabd269fa1bb62f8f`；CI #120 / Run ID 47731223855 / Attempt 1 / Job ID 146340807846 成功；實際 log 597 XCTest methods、31 BAT-102 tests、0 failures，62/62 steps success。BAT-102 未結案，正式 XPC、Helper、root、hardware execution 仍 denied。

## R08 review — CI verified
[現行 35 項安全驗收矩陣](CG-P08-013-R08-integration-review.md)：S28/P5/B2（離線證據分類，非產品完成率）。AC-023/032 仍受阻，production denied。

R08 commit `c53c940e71ca4e3808b9859afd137fbee8ef9522`；CI #121 / Run ID 47733690621 / Attempt 1 / push main 成功。

## R09 scope — CI verified
新增 testIndependentSessionBindingsPreserveVerifiedTarget：在 active synthetic session 中逐一改動 UID/PID/audit、console UID/generation/freshness、authorization epoch、power generation、host ID/generation、service generation、protocol version，共 12 個獨立負向情境。每次拒絕保持 synthetic verified revision、admitted count、dispatch count、phase 與 writer ownership 不變；原始封包仍可合法 prepare，第二 connection busy 不改 revision 或新增 admission，原 writer 可正常完成。沒有變更 production source 或 workflow。
R09 commit `e7acc418f1801f0d2656590b87f3bc1e26e17229`；CI #122 / Run ID 47742685562 / Attempt 1 / Job ID 146377323137；main push，62/62 steps success；實際 macOS log 確認新增方法 passed，32 BAT-102 tests、598 XCTest methods，均 0 failures。

## R10 evidence review
R08 的 35 項分類維持 S28/P5/B2。AC-008 的 synthetic binding 子條件證據增加，但仍未證明 OS peer authentication、獨立 connection/grant binding 全部負向條件；保守維持 P。AC-014 與 denied/busy 全域 assertion 已有非零 verified revision 不變證據，但 revision 並非真實 native target 值，不能宣稱所有分支或真實 OS 安全驗收通過。AC-023/032 freshness 仍受阻；不得解鎖 production。

R10 commit `d7421d136db0529434280578f4536cf114e828f6`；CI #123 / Run ID 47744656009 / Attempt 1 / main push 成功。

## R11 scope — CI verified
testConnectionAndGrantBindingProtectsMutationAndPreferences：獨立 connection/sessionID/nonce/nextSequence/wholeGrant mismatch，分別拒絕 prepare、private preference read/write；原始合法 capability 仍可完成新交易。修正僅限 test fixture validate：比對 immutable grant snapshot 的 nonce、nextSequence；非 production authentication 或 live sequence counter。
Commit `3cb1b6b4ad9e484c6bca440ec3fda2a011ff12cb`；CI #124 / Run ID 47753708067 / Attempt 1 / Job ID 146412175318；62/62 steps、599 XCTest methods、33 BAT-102 tests，0 failures；新增方法 passed。

## R12 scope — CI verified
testForeignUIDLogoutPreservesConsoleWriterAndPreferences：不同 UID 相同 audit number、同 UID 不同 audit number 的 synthetic logout 不影響合法 prepared writer；foreign logout 在 dispatched/acknowledged 仍保持 transaction、revision、preferences；合法完成且背景 admission denied。未建立真實背景登入。
Commit `0399f0d126f3298acf91012ccb758cd88cd1cce3`；CI #125 / Run ID 47755353884 / Attempt 1 / Job ID 146417333215；62/62 steps、600 XCTest methods、34 BAT-102 tests，0 failures；新增方法 passed。

## R13 scope — CI verified
testReconnectAfterVerifiedOrAcknowledgedNeverReplays：verified 後舊 handle/token、舊封包、新 session 重用舊 request ID 均拒絕，合法新交易可完成；acknowledged 後 disconnect 維持 reviewRequired，late readback 不解除 latch，不新增 dispatch 或 revision。與既有 prepared/dispatched reconnect 測試互補；非真實 UI/XPC reconnect。
Commit `e058e1ee5d5731c7aa7b242af8de1b2154e877bb`；CI #126 / Run ID 47760603227 / Attempt 1 / Job ID 146433903839；62/62 steps、601 XCTest methods、35 BAT-102 tests，0 failures；新增方法 passed。

## R14 evidence review
本節為 R08 35-case 矩陣的增量更新，保留歷史文件。分類仍 S28/P5/B2；其餘 28 個 S 項維持 R08 證據與限制，不代表正式 OS 或產品驗收。未變更 production source、workflow 或安全政策。

| Case | 分類 | 最新證據與剩餘缺口 |
|---|---|---|
| AC-008 | P | R09/R11 補獨立 synthetic identity/connection/grant mismatch 及合法對照；正式 OS peer authentication 未驗證。 |
| AC-017 | P | R12 補 foreign UID logout 與 audit number collision；未建立真實背景登入或 OS logout provider。 |
| AC-023 | B | 無獨立 freshness 信任根，不得把 prepared checkpoint 當成未執行的證明。 |
| AC-030 | P | R07 storeID 與 synthetic host evidence；未持久化可信 host origin。 |
| AC-032 | B | 有效舊 checkpoint 仍可能在 reopen 被接受；checksum 非 anti-rollback。 |
| AC-033 | P | 16 輪 RaceGate 並行測試與兩種順序的既有獨立測試；未保證兩種順序在並行測試內各出現，test-only gate 非正式服務鎖。 |
| AC-035 | P | R13 補 verified/acknowledged reconnect；真實 UI process/XPC transport 未驗證。 |

全域 assertions 增量：R09/R11 增加 denied/busy 的 nonzero synthetic revision 不變、無額外 admission/dispatch、private preference 不變；R12/R13 增加 unrelated logout、reconnect、late readback 不變與 review latch 證據。仍不宣稱所有分支、native target、OS secret isolation、跨 UID 互斥或獨立 restore executor 已驗收。AC-023/032 仍需另行核准 freshness 設計；production XPC、Helper、root、hardware execution 維持 denied。

## Next
CG-P08-013-R15：核對 R14 CI；補 AC-033 兩種確定順序的並行 caller 測試，明確標示 test-only ordering 與實際 coordinator 安全證據的界線；不以隨機輪數或測試 gate 代替正式跨 UID 互斥驗收。

## R15 scope — CI verified
新增 testOrderedConcurrentSwitchAndDispatchBothOutcomes，兩個 concurrent callers 以 semaphore 明確安排 switch-first 與 dispatch-first；各自檢查 phase、admission count、writer ownership、target、stale token denial 與 executor count，dispatch-first 另檢查 late ACK/readback 不解除 review。這是 test-only gate 的兩種序列順序，不是 production gate 或真正跨 UID 競態。
Commit `f4878007f5111392674e3c10ead9685cd8b862c0`；CI #128 / Run ID 47772761730 / Attempt 1 / Job ID 146472806776；main push，workflow success。實際 job log：36 BAT-102 tests、602 XCTest methods，均 0 failures。

## R16 integration evidence review
基準 R15 commit 與 CI #128；比對 R08 完整 35-case 矩陣、R14 增量與 R15 新測試。沿用保守分類 **S28/P5/B2**，不等於產品完成率。其餘 28 S 項沿用 R08，未重新宣稱所有 global assertions 通過。R15 補足 AC-033 的兩個確定順序，但正式服務 gate 缺口仍在，維持 P。

| Case | Status | Remaining evidence |
|---|---|---|
| AC-008 | P | R09/R11 synthetic bindings 已補；OS-enforced peer authentication 未驗證。 |
| AC-017 | P | R12 foreign UID/audit collision 已補；真實背景 session/logout provider 未驗證。 |
| AC-023 | B | 缺獨立 freshness 信任根，不能安全證明 reopen prepared 未 dispatch。 |
| AC-030 | P | storeID mismatch 已測；可信且持久化的 Host origin 未驗證。 |
| AC-032 | B | 有效舊 checkpoint reopen 仍可能被接受；checksum 非 anti-rollback。 |
| AC-033 | P | R15 明確覆蓋兩個 ordered concurrent caller outcomes；test-only serialization 不證明正式服務跨 process/UID single writer。 |
| AC-035 | P | R13 補 reconnect phase coverage；真實 UI restart/XPC transport 未驗證。 |

全域 assertions：R15 加強 stale dispatch denial、single writer、target 不變、late evidence 保留 review gate 與 mock dispatch count；沿用 R08/R14 對全域覆蓋、獨立 restore spy、native state、OS secret isolation 的限制。不得以測試數量替代驗收條件。

R16 只更新文件；不修改 production source、測試或 workflow，不選定新信任根、不開啟 XPC/Helper/root/hardware mutation。R16 CI 須於本文件提交後另行核對。

## Next after R16
CG-P08-013-R17：先核對 R16 CI，再整理 AC-023/032 freshness/anti-rollback 候選方案與可驗證的 crash-cut、host/store binding、失聯及回滾拒絕條件；僅設計比較，重大架構選擇須由專案擁有者核准。未取得可信 freshness 前不得放寬 reviewRequired 或宣稱 BAT-102 結案。


## R17–R20 — CI verified
R17 design comparison: [freshness design](CG-P08-013-freshness-design.md), commit `86f9cf6f729e92f9cb01483a3e4c12097d132364`, CI #130 / Run ID 47790433359 / Attempt 1, main push success. No trust model approved or implemented.

| Revision | Commit | CI / Run ID / Job ID (Attempt 1, main push) | XCTest / BAT-102 failures |
|---|---|---|---|
| R18 | `7dfe8046eee356871cc9510ec28ad1a94df384e0` | #131 / 47795254614 / 146547288617 | 603 / 37, zero failures |
| R19 | `0b9eef9e7d9fccd2394a8284bb75b9463e0d1164` | #132 / 47797709892 / 146555551477 | 604 / 38, zero failures |
| R20 | `6d7985852799b2682a75d2ea444a94678a994321` | #133 / 47799302633 / 146560939849 | 605 / 39, zero failures |

All three workflow runs succeeded. R20 actual build-test log explicitly shows all three ABA methods passed. The oracle is test-only; generation is synthetic, not a native monotonic authority.

## R21 evidence review
AC-028/034 supplemental ABA evidence (target A→B→A, generation advances):
- Before open: testIndependentTargetOracleRejectsPreDispatchABA denies admission, zero dispatch.
- After prepare/before dispatch: same method rejects stale session, aborts before dispatch, releases writer, zero dispatch.
- After dispatch/before ACK: testIndependentTargetOracleRejectsPreAcknowledgementABA preserves reviewRequired and writer held even after ACK and matching readback, one dispatch.
- After ACK/before confirm: testIndependentTargetOracleRejectsPostAcknowledgementABA preserves reviewRequired and writer held, one dispatch.
All scenarios check unknown target for both synthetic users, no publication of new revision, denial of subsequent B admission, unchanged final oracle value and generation advanced by two. These four cuts are not exhaustive; open-to-prepare is not independently covered by these ABA methods. No independent native restore executor spy or actual hardware readback is established.

Classification remains S28/P5/B2 per R08/R16. AC-028/034 retain S; AC-008/017/030/033/035 remain P; AC-023/032 remain B. Synthetic generation cannot detect full persistent state rollback. Valid older checkpoint reopen remains a known limitation; no claim of full fail-closed freshness. No production permission, source, workflow, root, Helper or XPC changes. R21 documentation only; its CI must be verified separately.

## Next after R21
CG-P08-013-R22: verify R21 CI; inspect remaining synthetic open-to-prepare ABA cut and add independent regression evidence if absent. Keep freshness architecture decision pending; do not unlock production or claim BAT-102 completion.


## R21/R22 — CI verified
R21 documentation commit `e6f94e9623f2a1dd060263948e85df29ae97e9dc`; CI #134 / Run ID 47812814955 / Attempt 1 / main push success.
R22 commit `9367e6ae1c72193ec7e04b51c9ce5820fa6b959c`; CI #135 / Run ID 47814675799 / Attempt 1 / Job ID 146613683865 / main push success. Actual build-test log: 606 XCTest methods, 40 BAT-102 methods, zero failures. All four named ABA methods explicitly passed.

## R23 evidence review
Five identified synthetic ABA cuts now have executed evidence; this supersedes the open-to-prepare gap noted in R21, not the original acceptance requirements.

| Cut | Method suffix (testIndependentTargetOracle...) | Expected and observed through passing assertions |
|---|---|---|
| Before open | RejectsPreDispatchABA | Denied admission, zero dispatch |
| After open, before prepare | RejectsPrePrepareABA | Stale session; repeated prepare and private preference read/write denied; zero admission and dispatch |
| After prepare, before dispatch | RejectsPreDispatchABA | Aborted before dispatch, writer released, zero dispatch |
| After dispatch, before ACK | RejectsPreAcknowledgementABA | Review retained through late ACK and confirm; one dispatch |
| After ACK, before confirm | RejectsPostAcknowledgementABA | Review retained through confirm; one dispatch |

All five cuts assert both users' target unknown, no new revision, denial of subsequent B admission, final oracle value unchanged with generation advanced twice. These are deterministic synthetic observations, not an exhaustive race schedule, durable freshness proof, native readback, or evidence that preference values remained unchanged after revocation (the revoked capability cannot inspect them).

S28/P5/B2 remains unchanged. AC-028/034 retain S. AC-008/017/030/033/035 remain P; AC-023/032 remain B. Existing valid older checkpoint reopen limitation and missing independent native restore spy remain. No production code, workflow, hardware permissions or trust model changes.

## Next after R23
CG-P08-013-R24: verify R23 CI; inspect the existing verified-state external-conflict test and independent oracle tests for a distinct post-confirmation ABA cut. Add a regression only if absent, preserving historical verified revision while suppressing stale target publication and preventing new dispatch. If already covered, identify the next independent gap rather than repeat coverage. Keep architecture approval pending; do not claim BAT-102 completion.


## R23/R24 — CI verified
R23 documentation commit `f5c5a48b7d6dcc3ee168878b66647b8d3044e5d0`; CI #136 / Run ID 47815876014 / Attempt 1 / main push success.
R24 commit `6ad1268b0128569bfed4564f3408125ffd2e9219`; CI #137 / Run ID 47818009815 / Attempt 1 / Job ID 146625020143 / main push success. Actual build-test log: 62/62 steps success, 607 XCTest methods, 41 BAT-102 methods, zero failures. testIndependentTargetOracleRejectsPostVerificationABA explicitly passed.

## R25 evidence review
R24 adds a sixth identified synthetic ABA cut after confirmation. Prior five cuts remain as documented in R23. R24 proves via passing assertions that verified historical phase and revision 1 remain unchanged, both users' current target is unknown, an existing fresh session is revoked, stale token and new admission are denied, writer is not held, and admitted/dispatch counts remain one. The independent synthetic oracle value returns to its baseline while generation advances twice. The fixture conflict gate blocks new admission; historical phase remains verified, not reviewRequired. Do not confuse historical verification with current target trust.

Six identified cuts have executed regression evidence, not exhaustive concurrency, native readback, persistent freshness or actual cross-UID authorization. S28/P5/B2 remains unchanged. AC-028/034 retain S; AC-008/017/030/033/035 remain P; AC-023/032 remain B. The independent restore executor spy and production OS evidence remain missing. Valid old checkpoint reopen remains a known limitation. R25 is documentation only, no trust model approved, no production permission/source/workflow changes.

## Next after R25
CG-P08-013-R26: verify R25 CI; inspect existing offline coordinator recovery/restore tests and execution boundaries to determine whether an independent test-only restore/dispatch spy can be added without changing production architecture. If not, document the concrete boundary and prioritize a read-only platform feasibility review of remaining OS evidence. Avoid repeating equivalent ABA cuts. Architecture approval remains pending; do not enable hardware mutation or claim BAT-102 completion.


## R26 execution boundary review
Baseline R25 commit `f2824d4e4683766ace83f9c1a0c9510e4409a48d`; CI #138 / Run ID 47821907102 / Attempt 1 / main push success.

Source inspection:
- OfflineSingleWriterCoordinator.swift: private OfflineMockExecutorSpy is a concrete counter-only struct. Its sole handoff call is in dispatch, after observe, token/phase checks and successful persist, under coordinator lock. diagnostics reads that same count; it is not independent evidence. No executor injection, native callback or restore command dispatch exists in this coordinator; prepare accepts only mockOperation. invalidateActive, close, revokeAll, recoveryQuery and reopen do not invoke handoff. Reopen creates no callback token.
- OfflineSingleWriterCoordinatorTests, OfflineRecoveryQueryTests and OfflineDurableTransactionTests cover revocation order, replay, expiry, storage failure and durable cuts using diagnostics; durable tests also cover subprocess SIGKILL. They do not establish independent native executor monitoring.
- MockHardwareBackend.swift implements BatteryBackend but is final, with private seen/revision and explicit mock execute including restoreAdapter/restoreSystem. Readback revision/appliedRequestID can evidence applied mock state, not every attempted call. MockSystemHandover.begin accepts concrete MockHardwareBackend and explicitly executes restoreSystem; verify reads back and releases. MockSystemHandoverTests cover explicit handover, fault and release rules. This is a separate fixture boundary, not connected to BAT102 offline coordinator.

Conclusion: adding a test-driver counter that increments when calling coordinator.dispatch would count attempts, not actual handoffs; a disconnected restore spy with zero calls is vacuous. Injecting a callback/backend into coordinator would change its deliberately counter-only locked execution boundary. Do not add an arbitrary callback under lock or general executor interface solely for coverage. No independent spy implemented; no new acceptance credit. A future approved design must distinguish attempted versus accepted versus applied calls and restore commands, provide an observed positive control, retain atomic revocation/handoff ordering, and exercise denial/recovery paths without native mutation.

S28/P5/B2 unchanged; AC-023/032 blocked, no trust model approval. R26 documentation only, no source or workflow changes.

## Next after R26
CG-P08-013-R27: verify R26 CI, then conduct read-only macOS platform feasibility review for AC-008/017 (peer identity and console/audit session lifecycle) with official API evidence, explicit deployment/version limits and a non-mutating verification plan. Do not install a helper or choose production transport without approval. Keep independent executor evidence outstanding.
