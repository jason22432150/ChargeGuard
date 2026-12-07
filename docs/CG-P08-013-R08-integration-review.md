# CG-P08-013-R08 — BAT-102 Integration Safety Review

日期：2026-12-07（台灣時間）
基準 commit `97bd6c30c3e5c46637932c2fabd269fa1bb62f8f`；CI #120 / Run ID 47731223855 / Attempt 1 / Job ID 146340807846。實際 macOS log：597 XCTest methods、31 BAT-102 tests、0 failures；62/62 steps success。R06 CI #119 亦成功。此文件取代 R05 的現行證據分類，不改寫歷史紀錄。

## 結論與分類規則

S = 已有指定離線情境證據，P = 部分證據，B = 明確阻礙。不是產品功能完成率、正式 OS 安全驗收或全部 global assertions 的通過判定。由 R05 的 S22/P11/B2 更新為 **S28/P5/B2**；AC-002/012/013/018/028/029 因 R06/R07 新證據由 P 改 S，AC-030 仍 P。未調整原需求或安全閘門。

## 35 項現行驗收矩陣

所有方法名稱均核對目前原始碼及 CI #120 log；同一方法可對應多個 case。未改列仍沿用 R05 證據限制。

| Case | 分類 | XCTest 方法 | 證據及限制 |
|---|---|---|---|
| BAT102-AC-001 | S | testSharedVerifiedRevisionAndIsolatedPreferences | 同一 fixture 的 A/B 在 synthetic confirm 後讀到相同 revision；非 native readback。 |
| BAT102-AC-002 | S | testSharedVerifiedRevisionAndIsolatedPreferences; testPrivatePreferencesDenyForeignAndRevokedCapabilities | CI #119/#120：兩 UID 的 preference 隔離、foreign caller/subject 與 revoked session 均拒絕，原值保持。只證明 synthetic capability，非 OS privacy 或 secret isolation。 |
| BAT102-AC-003 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 空 authorization policy 拒絕 open。 |
| BAT102-AC-004 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 非 console UID 拒絕 open。 |
| BAT102-AC-005 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer; testConsoleLossAndAuthorizationChangeRevokeExistingSession | none console 拒絕新 session；舊操作失效。 |
| BAT102-AC-006 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | fresh=false 拒絕 open；不是 OS freshness clock。 |
| BAT102-AC-007 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 非 allowlist synthetic peer 拒絕。 |
| BAT102-AC-008 | P | testPeerBindingAndGenerationCannotBeReused; testForeignHostAndChangedHostGenerationDenyMutation; testServiceGenerationRestartRequiresFreshHandshake | 欄位綁定與多項 invalidation 已測；未逐一獨立證明每個 binding 與 OS peer authentication。 |
| BAT102-AC-009 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | A→B console generation 改變使 A 舊 handle 無效。 |
| BAT102-AC-010 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | 舊 A request 被拒，沒有 dispatch；背景 App 是 synthetic。 |
| BAT102-AC-011 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | B 須明確 policy allow、fresh grant/new nonce。 |
| BAT102-AC-012 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake; testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare; testOldNonceCannotAuthenticateNewUserAndRevokesCapability; testDuplicateRequestAndOutOfOrderSequenceNeverDispatch | CI #119/#120：舊封包、舊 nonce、新 session 下重用 request ID、重複與跳號拒絕；正常下一序號可用。非正式 transport。 |
| BAT102-AC-013 | S | testConcurrentDifferentUIDAdmissionOnlyConsoleUserAccepted; testConcurrentSwitchAndDispatchNeverAdmitTwoWriters; testBusySecondConnectionNeverQueues | CI #119/#120：16 輪兩個 synthetic UID 同時提出 mutation，固定 console A，僅一筆 admitted，另一筆 denied。test-only lock 序列化，非跨 OS process/UID。 |
| BAT102-AC-014 | S | testBusySecondConnectionNeverQueues | 第二請求 busy；完成第一筆後未自行 dispatch。 |
| BAT102-AC-015 | S | testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare | 未 handoff 即撤銷，abortedBeforeDispatch，已使用 ID 仍拒絕。 |
| BAT102-AC-016 | S | testSwitchAfterDispatchRetainsReviewAndLateEvidence | handoff 後 review、禁止再次 dispatch。 |
| BAT102-AC-017 | P | testExactAuditSessionLogoutDoesNotRevokeUnrelatedSession | 同 UID 不同 audit session 精確關閉；未建立不同 UID 的真實背景登入。 |
| BAT102-AC-018 | S | testConsoleLossOrEpochChangeRevokesAllActiveHandles; testConsoleLossAndAuthorizationChangeRevokeExistingSession | CI #119/#120：三個 active handles 全數撤銷，舊 mutation/preference/dispatch 拒絕，prepared abort，重新握手。非 OS console provider。 |
| BAT102-AC-019 | S | testSleepBeforeDispatchAndWakeRequiresFreshEvidence | prepared sleep 取消且零 dispatch。 |
| BAT102-AC-020 | S | testSleepAfterDispatchOrAckKeepsReviewAcrossWake | dispatched/acknowledged sleep 後 review 持續，無再 dispatch。 |
| BAT102-AC-021 | S | testSleepBeforeDispatchAndWakeRequiresFreshEvidence | wake 無新 console evidence 拒絕；舊 grant 拒絕。 |
| BAT102-AC-022 | S | testServiceGenerationRestartRequiresFreshHandshake; testDurableUnfinishedCutsBlockHandoverAndNeverReplay | synthetic generation + 新 coordinator 重開，舊 handle/封包拒絕；非 OS daemon process。 |
| BAT102-AC-023 | B | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | prepared reopen 保留 reviewRequired；缺獨立 freshness 證據，不符合原規格有充分證據時 abort 的成功路徑。 |
| BAT102-AC-024 | S | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | dispatched durable reopen 保留 review，零 replay/dispatch、checkpoint bytes 不變。 |
| BAT102-AC-025 | S | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | acknowledged reopen 同樣 review，current target unknown。 |
| BAT102-AC-026 | S | testVerifiedTargetUnchangedAcrossLogoutAndSleepWake; testDurableTerminalHistoryIsReadOnlyAcrossUserHandover | logout/sleep 保留 revision；重開保留 terminal history、拒 replay、無 restore；不宣稱 current target 已知。 |
| BAT102-AC-027 | S | testReadbackMismatchDoesNotPublishTarget | synthetic mismatch review，target revision 不增加。 |
| BAT102-AC-028 | S | testExternalConflictNeverOverwritesOrPublishesCachedTarget; testIndependentTargetOracleBlocksAdmissionAndPreparedDispatch; testIndependentTargetOracleQuarantinesLateReadback | CI #120：獨立 synthetic oracle 的值與 generation 改變觸發 conflict，無額外 dispatch、無 cached target 發布，外部值保持；無真實 native observer/寫入或 restore spy。 |
| BAT102-AC-029 | S | testConsoleLossOrEpochChangeRevokesAllActiveHandles; testConsoleLossAndAuthorizationChangeRevokeExistingSession | CI #119/#120：UID allowlist 不變而 epoch 更新仍撤銷三個 handles，fresh handshake epoch 不同。 |
| BAT102-AC-030 | P | testForeignHostAndChangedHostGenerationDenyMutation; testHostMismatchAfterDispatchRetainsReview; testDurableJournalRejectsWrongStoreIDAndSyntheticForeignHost | CI #120：實際 storeID 不符拒絕 reopen，合成 Host ID/generation 不符拒絕 session，checkpoint 不變；journalOrigin 由 driver 提供、未持久化且無可信來源，不能證明防跨 Host migration。 |
| BAT102-AC-031 | S | testServiceAndProtocolVersionMismatchRejectsAdmission | 不相容版本拒絕，無 fallback 路徑。 |
| BAT102-AC-032 | B | testJournalFaultBlocksHandoverWithoutRepairOrDispatch | live missing/corrupt/older bytes 拒絕，missing/corrupt reopen 拒絕；有效舊 checkpoint 在 reopen 可被接受，freshness 不符。 |
| BAT102-AC-033 | P | testConcurrentSwitchAndDispatchNeverAdmitTwoWriters; testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare; testSwitchAfterDispatchRetainsReviewAndLateEvidence | 兩種確定順序及並行測試已存在，test-only gate 序列化而非實際服務；競態測試未保證兩分支都在並行輪次出現。 |
| BAT102-AC-034 | S | testSwitchAfterDispatchRetainsReviewAndLateEvidence | late ACK/readback 保留 review，不更新 verified revision。 |
| BAT102-AC-035 | P | testReconnectNeverReplaysOldMutation; testDurableTerminalHistoryIsReadOnlyAcrossUserHandover | fresh handle/owner/recovery lookup 不重播；沒有 UI process restart 與 XPC transport。 |

## 全域 assertions：重新審查

| 原規格全域條件 | R08 結論 |
|---|---|
| 拒絕時 executor count 不增加 | 多個負向測試檢查 mockDispatchCount，R06/R07 加強；未逐一對所有分支套用共享 oracle。 |
| 全機同時最多一筆 mutation | offline coordinator 真實單 writer；兩 synthetic UID 已測，外層 test-only gate 不能證明 OS 跨 UID 互斥。 |
| busy/denied 不改變 verified target | R06 replay 與 R07 external oracle 有值/計數檢查；非真實 native state，未全域覆蓋。 |
| 切換/logout/sleep/restart 不自動 restore | fixture 無 native restore path；R07 外部值保持，但無獨立 restore executor spy。 |
| outcome unknown 不自動 retry | review latch、late evidence、reopen bytes 及 dispatch count 有證據；無 production executor。 |
| reviewRequired/fault latch 禁止新 mutation | fixture gate 有證據；有效舊 checkpoint reopen 的 freshness 缺口未修。 |
| 不同使用者不得讀取 private preference/session secrets | R06 已補 caller/session/subject 隔離與 revoked capability；trusted driver 仍可見 grant/nonce，OS secret isolation 未證明。 |
| simulated=true，production/hardware=false | assertSafety 與 recovery reply flags 已測；不等於所有正式診斷輸出完整。 |

## AC-023/032：freshness 與 fail-closed 設計界線

現有 checksum/storeID/canonical encoding/同 UID advisory lock 無法識別有效舊 checkpoint。不得將 prepared marker 缺失視為未 dispatch 的充分證據。保留 reviewRequired，禁止自動 replay、restore、重新 admission；本輪不修改 runtime。注意：目前離線 store 在有效舊 checkpoint reopen 時仍可能接受，故不得宣稱已實作完整 fail-closed freshness gate。

| 候選（未選定） | 必須驗證的條件 | 限制 |
|---|---|---|
| 本機 journal + hash chain | 完整性、順序、原子寫入 | 整鏈可被一起回滾，不是 freshness 信任根。 |
| Keychain/受保護儲存 | Host identity、金鑰生命週期、備份還原、重裝、跨 UID 存取 | 金鑰不等於不可回滾的單調計數。 |
| 獨立 monotonic witness | 獨立信任根、不可重用 generation、原子提交順序、斷電/失聯/重設、Host binding、重播拒絕 | 需要平台實測與產品決策；不得假設 Mac 具 TPM NV 介面，亦未採用外部服務。 |
| 無可信 freshness 時維持唯讀 | 拒絕 mutation，不宣稱 current target 已知；保留只讀診斷 | 安全預設，無完整 production recovery 能力。 |

後續設計驗收：可信 witness 必須可獨立驗證 host/store/epoch/sequence/checkpoint digest 的綁定；缺失、舊值、異常跳號、不同 Host、通訊失敗、寫入順序不一致時拒絕 mutation。須以 crash-cut 矩陣分別涵蓋 journal 與 witness 更新之前/之後的 crash，未確認一致性不允許重新執行；不在本輪選擇實作順序或信任根。

## 剩餘工作

- P：AC-008 binding 獨立負向證據、AC-017 真實背景 session、AC-030 可信 Host-bound journal、AC-033 實際 service gate、AC-035 真實 UI/XPC reconnect。
- B：AC-023、AC-032，須另行核准 freshness 設計與驗證，不能以 CI 綠燈消除。
- 正式 Team ID/Bundle ID、雙向簽署身分、operator policy、console/audit provider、跨 UID single writer、Helper privilege/service 選型、power-loss evidence、native readback/restore、實機 GUI 與硬體控制仍待完成。
- 不新增 root、正式 XPC、Helper 安裝或 native writer，不改 production denied 狀態；未實作/未驗收不得標記完成。

## Next

CG-P08-013-R09：先核對 R08 CI，補強可在離線層完成的 AC-008 單一 binding 負向矩陣及 denied/busy 的狀態不變 assertion；真正 OS 安全驗收及 freshness 產品決策維持待辦。R08 是文件交付，不新增測試或改變 production architecture。
