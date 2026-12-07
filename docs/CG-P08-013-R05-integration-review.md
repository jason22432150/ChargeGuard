# CG-P08-013-R05 — BAT-102 Integration Safety Review

日期：2026-12-07（台灣時間）
審查基準：`7c34b987350018c58b31e501be7b940e46307dfd`；CI #117 / Run ID 47723708534 / Job ID 146317008072 / Success。
實際 job log：62/62 steps success，589 XCTest methods、0 failures，23 BAT102MultiUserFixtureTests methods 全數通過。Run Attempt 未提供。R05 為文件審查，沒有新增 runtime 或測試；本次文件 commit CI 待驗。

## 結論

35 項原規格全部已逐項對照測試方法與限制，但不可宣稱 BAT-102 全部驗收完成。依本次保守分類：S（已具指定離線情境證據）22；P（部分證據，尚需補測或跨層整合）11；B（存在已知規格阻礙）2。S 不等於 production 或所有 global assertions 已證明；P/B 不因 CI 綠燈而改判。所有 production flags 保持 denied。P08-013 尚未結案；本次只完成 review deliverable。

## 逐項證據矩陣

所有列的 XCTest 方法均為 CI #117 實際通過的 BAT102MultiUserFixtureTests 方法；一個方法可覆蓋多個 case，方法名稱不代表完整驗收。S/P/B 為 review 判定，不是測試 pass/fail。

| Case | 分類 | XCTest 方法 | 證據及限制 |
|---|---|---|---|
| BAT102-AC-001 | S | testSharedVerifiedRevisionAndIsolatedPreferences | 同一 fixture 的 A/B 在 synthetic confirm 後讀到相同 revision；非 native readback。 |
| BAT102-AC-002 | P | testSharedVerifiedRevisionAndIsolatedPreferences | 不同 UID preference 值分離；API 直接接受 peer 參數，未證明呼叫者不能查其他 UID。 |
| BAT102-AC-003 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 空 authorization policy 拒絕 open。 |
| BAT102-AC-004 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 非 console UID 拒絕 open。 |
| BAT102-AC-005 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer; testConsoleLossAndAuthorizationChangeRevokeExistingSession | none console 拒絕新 session；舊操作失效。 |
| BAT102-AC-006 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | fresh=false 拒絕 open；不是 OS freshness clock。 |
| BAT102-AC-007 | S | testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer | 非 allowlist synthetic peer 拒絕。 |
| BAT102-AC-008 | P | testPeerBindingAndGenerationCannotBeReused; testForeignHostAndChangedHostGenerationDenyMutation; testServiceGenerationRestartRequiresFreshHandshake | 欄位綁定與多項 invalidation 已測；未逐一獨立證明每個 binding 與 OS peer authentication。 |
| BAT102-AC-009 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | A→B console generation 改變使 A 舊 handle 無效。 |
| BAT102-AC-010 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | 舊 A request 被拒，沒有 dispatch；背景 App 是 synthetic。 |
| BAT102-AC-011 | S | testSwitchRequiresFreshExplicitlyAuthorizedHandshake | B 須明確 policy allow、fresh grant/new nonce。 |
| BAT102-AC-012 | P | testSwitchRequiresFreshExplicitlyAuthorizedHandshake; testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare | 跨 session 舊封包與已用 request ID 拒絕；BAT-102 專屬 nonce/sequence 單欄負向向量尚不足，P08-011 有既有底層測試。 |
| BAT102-AC-013 | P | testConcurrentSwitchAndDispatchNeverAdmitTwoWriters; testBusySecondConnectionNeverQueues | 競態為 switch/dispatch/新 prepare；busy 為同 peer 兩 connection，尚非兩 UID 同時送 mutation 的專屬測試。 |
| BAT102-AC-014 | S | testBusySecondConnectionNeverQueues | 第二請求 busy；完成第一筆後未自行 dispatch。 |
| BAT102-AC-015 | S | testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare | 未 handoff 即撤銷，abortedBeforeDispatch，已使用 ID 仍拒絕。 |
| BAT102-AC-016 | S | testSwitchAfterDispatchRetainsReviewAndLateEvidence | handoff 後 review、禁止再次 dispatch。 |
| BAT102-AC-017 | P | testExactAuditSessionLogoutDoesNotRevokeUnrelatedSession | 同 UID 不同 audit session 精確關閉；未建立不同 UID 的真實背景登入。 |
| BAT102-AC-018 | P | testConsoleLossAndAuthorizationChangeRevokeExistingSession | console none 拒絕與撤銷一筆舊 session；需補多個 active handle 的全數撤銷 assertion。 |
| BAT102-AC-019 | S | testSleepBeforeDispatchAndWakeRequiresFreshEvidence | prepared sleep 取消且零 dispatch。 |
| BAT102-AC-020 | S | testSleepAfterDispatchOrAckKeepsReviewAcrossWake | dispatched/acknowledged sleep 後 review 持續，無再 dispatch。 |
| BAT102-AC-021 | S | testSleepBeforeDispatchAndWakeRequiresFreshEvidence | wake 無新 console evidence 拒絕；舊 grant 拒絕。 |
| BAT102-AC-022 | S | testServiceGenerationRestartRequiresFreshHandshake; testDurableUnfinishedCutsBlockHandoverAndNeverReplay | synthetic generation + 新 coordinator 重開，舊 handle/封包拒絕；非 OS daemon process。 |
| BAT102-AC-023 | B | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | prepared reopen 保留 reviewRequired；缺獨立 freshness 證據，不符合原規格有充分證據時 abort 的成功路徑。 |
| BAT102-AC-024 | S | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | dispatched durable reopen 保留 review，零 replay/dispatch、checkpoint bytes 不變。 |
| BAT102-AC-025 | S | testDurableUnfinishedCutsBlockHandoverAndNeverReplay | acknowledged reopen 同樣 review，current target unknown。 |
| BAT102-AC-026 | S | testVerifiedTargetUnchangedAcrossLogoutAndSleepWake; testDurableTerminalHistoryIsReadOnlyAcrossUserHandover | logout/sleep 保留 revision；重開保留 terminal history、拒 replay、無 restore；不宣稱 current target 已知。 |
| BAT102-AC-027 | S | testReadbackMismatchDoesNotPublishTarget | synthetic mismatch review，target revision 不增加。 |
| BAT102-AC-028 | P | testExternalConflictNeverOverwritesOrPublishesCachedTarget | 注入 conflict latch、target unknown，無第二次 dispatch；沒有獨立 external target value/寫入 spy 或真實 native observer。 |
| BAT102-AC-029 | P | testConsoleLossAndAuthorizationChangeRevokeExistingSession; testSwitchRequiresFreshExplicitlyAuthorizedHandshake | policy epoch 變更拒絕舊 handle；缺同 UID 保留授權但 epoch 變更及多 handle 完整矩陣。 |
| BAT102-AC-030 | P | testForeignHostAndChangedHostGenerationDenyMutation; testHostMismatchAfterDispatchRetainsReview | synthetic foreign host 拒絕；storeID 不等於 host identity，缺 journal migration 驗收。 |
| BAT102-AC-031 | S | testServiceAndProtocolVersionMismatchRejectsAdmission | 不相容版本拒絕，無 fallback 路徑。 |
| BAT102-AC-032 | B | testJournalFaultBlocksHandoverWithoutRepairOrDispatch | live missing/corrupt/older bytes 拒絕，missing/corrupt reopen 拒絕；有效舊 checkpoint 在 reopen 可被接受，freshness 不符。 |
| BAT102-AC-033 | P | testConcurrentSwitchAndDispatchNeverAdmitTwoWriters; testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare; testSwitchAfterDispatchRetainsReviewAndLateEvidence | 兩種確定順序及並行測試已存在，test-only gate 序列化而非實際服務；競態測試未保證兩分支都在並行輪次出現。 |
| BAT102-AC-034 | S | testSwitchAfterDispatchRetainsReviewAndLateEvidence | late ACK/readback 保留 review，不更新 verified revision。 |
| BAT102-AC-035 | P | testReconnectNeverReplaysOldMutation; testDurableTerminalHistoryIsReadOnlyAcrossUserHandover | fresh handle/owner/recovery lookup 不重播；沒有 UI process restart 與 XPC transport。 |

## Global assertions 審查

| 原規格全域條件 | 結論 |
|---|---|
| 拒絕時 executor count 不增加 | 多數情境有 assertSafety 計數；未在每個分支獨立檢查。 |
| 全機同時最多一筆 mutation | 真實 offline coordinator 單一 writer；外層競態為 test-only gate，非跨 UID OS boundary。 |
| busy/denied 不改變 verified target | 多項 synthetic revision assertions；尚未對所有拒絕原因建立共享 snapshot oracle。 |
| 切換/logout/sleep/restart 不自動 restore | 無 native restore path，history/dispatch count 保留；未設獨立 restore spy。 |
| dispatch outcome unknown 不自動 retry | review latch、late evidence、reopen bytes 與 dispatch count 已測；沒有 production executor。 |
| reviewRequired/fault latch 禁止新 mutation | fixture open 與 coordinator prepare 負向驗證；valid rollback after teardown 仍是例外缺口。 |
| 不同 user 不可讀取他人 private preferences/session secrets | 不通過完整驗收：preference getter/setter 接受任意 synthetic peer，Session 包含 nonce/grant；只有 trusted test driver，沒有 caller-scoped privacy boundary。需補 dedicated negative tests，不把合成能力當 OS 身分。 |
| simulated=true、production/hardware false | assertSafety 檢查 fixture/coordinator flags；recovery reply 另查 executionAuthorized；不宣稱每個外部診斷輸出都已實作。 |

## Journal freshness：AC-023 / AC-032 阻礙

- Checkpoint checksum、canonical encoding、storeID 與 current-UID advisory lock 只能建立離線一致性及 cooperating owner 邊界；不是來源認證、freshness 或 anti-rollback。
- Live owner 比對 confirmedBytes，可偵測缺失/變更；新 owner 無獨立 expected latest generation。R04 testJournalFaultBlocksHandoverWithoutRepairOrDispatch 明確觀察 valid older checkpoint 可被 reopen，不允許把此行為稱為防回滾成功。
- Prepared 不能單憑缺 dispatch marker 證明 native call 未執行（可能是舊 checkpoint）；保持 reviewRequired。只有可信 durable/independent freshness 證據與明確原子性模型全部通過後，才可另行評估安全取消。
- Terminal history 不等於目前 native target；不得據此自動 restore 或允許真實寫入。

候選方案（設計比較，未選定）：

| 方案 | 適用性 | 缺口 |
|---|---|---|
| 同一磁碟 journal + checksum/hash chain | 損毀/順序異常檢查、低複雜度 | 整鏈與 metadata 可一起回滾 |
| OS 受保護儲存/Keychain 搭配獨立 generation | 候選本機身分或金鑰保護 | 金鑰保護不等於單調計數；備份還原、重裝、跨帳號與同步原子性需獨立實測 |
| 獨立可信 monotonic witness | 若可用，能提供獨立 freshness 證據 | 需驗證平台能力、斷電順序、可用性、重設、失聯與信任邊界；不可假設 Mac 有可用 TPM NV 介面 |
| 無可靠 witness 時唯讀/fail-closed | 不需新增高權限服務，維持現有安全邊界 | 無法開放完整 production mutation/recovery |

任何候選皆未獲採用或完成實機驗證；不得改動現有安全閘門以通過 AC-023。

## Production blockers

延續 ADR-012-16～22 與 P08-011：正式 Team ID/Bundle ID、雙向 OS code signing identity、明確 operator policy、可信 console/audit session provider、是否需要 root 與全機 service、跨 UID single writer、host-bound journal、獨立 freshness、power-loss evidence、硬體 capability/readback/restore、實機測試仍未解決。不能由本 review 核准任何產品決策。

## Next

CG-P08-013-R06（review 後建議的延續修訂）：先核對 R05 CI；補足 caller-scoped synthetic privacy、multi-handle revocation、nonce/sequence 與全域 assertion 證據。僅 test harness，不做正式 API 或 OS authentication。AC-023/032 另需 freshness 設計及明確決策；無證據前不解除 review/fault latch。整體 BAT-102 及 production readiness 不標記完成。
