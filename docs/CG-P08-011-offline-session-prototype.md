# CG-P08-011 — Offline Session Protocol Prototype
日期：2026-12-06。前置 P08-010-R03，Commit `e5f924e49999bd9347ca2ac7de673db3a528590f`，CI #97 / Run ID `47631811797` / Attempt 1 / Success。R01 通過 CI #98（Run ID `47632658920` / Attempt 1 / Success，Commit `b380c082f1ba430e1d95fe05822622cec6e64f04`）；58 steps success，526 XCTest methods、0 failures。R02 通過 CI #99（Run ID `47634801142` / Attempt 1 / Success，Commit `55920a7e6829d980ecc5fc0f7648a6e1cd8d0fdd`）；59 steps success，536 XCTest methods、0 failures。R03 通過 CI #100（Run ID `47635687608` / Attempt 1 / Success，Commit `a04bd81233a7bcaac1a6922dc2840aa418d88596`）；60 steps success，547 XCTest methods、0 failures。R04 CI #101（Run ID `47636645093` / Attempt 1 / Failure，Commit `2c44ceb425b1cf3da4fd8816e54ace98846008f4`）Build 成功、Unit tests 失敗；R05 修正測試時鐘通過 CI #102 / Run ID `47638268486` / Attempt 1 / Success，554 XCTest methods、0 failures、61 steps success；R06 crash/capacity/semantic tests 通過 CI #103 / Run ID `47639749801` / Attempt 1 / Success；61 steps、558 XCTest methods、0 failures。R07 recovery-only query 通過 CI #104 / Run ID `47642783385` / Attempt 1 / Success；62 steps success、566 XCTest methods、0 failures。R08 整合安全審查完成，結論與 production blockers 見 `docs/CG-P08-011-review.md`。

## 範圍與子任務
- R01：獨立 v2 request/reply codec、closed grammar、canonical typed intent、golden/negative vectors、v1 isolation（CI #98 通過）。
- R02：mock session admission、fresh nonce/connection binding、sequence exhaustion、expiry/rate/capacity（S02 離線範圍 CI #99 通過）。
- R03：mock single-writer coordinator、revocation race、executor spy（S03 離線範圍 CI #100 通過）。
- R04：offline durable transaction / crash cuts（S04），不選定 production store。
- R05：offline recovery lookup 與整合驗收（S05）。
上述為五項離線原型任務；若失敗需沿用目前任務並增加 revision，後續編號以實際進度更新。S06–S10 仍不在本任務。Production 全部 denied，沒有 XPC listener、root Helper、SMAppService、native writes 或新 dependency。

## R01 候選 wire contract
獨立 OfflineIPCCodec，維持 IPC v1、App/CLI、anonymous XPC 不變。request 精確七欄：version=數值 token 2、canonical lowercase UUID requestID/sessionID、64 lowercase hex nonce、UInt64 canonical decimal string sequence (1...max)、command、arguments object。指令 syntheticStatus/{}、mockOperation/{scenario: 既有 IPCScenario}、recoveryLookup/{operationID: canonical UUID}。不接受其他命令或任意路徑/硬體參數。Reply 精確五欄：version、requestID、sessionID、sequence、result；解碼必須提供原 request，核對三識別欄位與 command-specific result。所有結果 synthetic，不表示物理操作成功。Nonce 格式檢查不等於 session 驗證；handshake、實際 session/nonce/sequence admission 交 R02。沒有 transport adapter。

採用獨立狹義 JSON grammar（objects、strings、exact token 2），限制 bytes（4096 / 262144）、depth 4、總 fields 32；用 Foundation JSONDecoder 驗證每個字串 token，檢查 decoded duplicate keys，再驗證精確 schema。允許合法 whitespace/key order/string escapes 的同一語義；不允許 arrays、bool、null、任意 number、2.0、2e0、非法 escape/trailing data 或未知欄位。只新增候選 codec，不改共享 StrictJSON。此窄 grammar 是離線實作決策，尚非正式 wire contract。

## Canonical intent / SHA-256
ASCII domain ChargeGuard/operation/v2 + NUL + UInt16 BE 2 + request UUID 16 bytes + session UUID 16 bytes + UInt64 BE sequence + fixed command tag + typed argument bytes。tag 01 syntheticStatus、02 mockOperation（scenario tag 01 hysteresis、02 dischargeRecovery、03 thermalConflict、04 recoveryTimeout、05 sleepWake、06 thermalEscalation）、03 recoveryLookup（operation UUID 16 bytes）。所有欄位固定長度，沒有變長 argument；若未來增加變長欄位需明確 length-prefix 及 review。nonce 不進 digest；digest 不是 MAC/簽章/anti-rollback proof。所有編碼仍是 candidate，不是正式 protocol。

三組 golden bytes/hash 已用獨立 Python 計算（uuid.UUID.bytes、struct.pack big-endian、hashlib.sha256），固定 request 11111111-1111-4111-8111-111111111111，session 22222222-2222-4222-8222-222222222222，sequence 1，lookup operation 33333333-3333-4333-8333-333333333333：
- status: 2b937e376ac6e72f78813f53a9b2c3ebbcb8cf27421f2c610f4a662b9d0c468f
- mock hysteresis: 17328c2579e41e7f5d0e9dc9d073768d914d2924a2d2e48b12f6b4d2b0c33275
- lookup: 86ac52464d92975df78901f8426b55edee25e551be105677f9dc13e30e71ed95

## 驗收
OfflineIPCCodecTests 包含 10 test methods，涵蓋 V01–V10 codec 部分：all typed commands、sequence 1/max、invalid syntax/overflow、UUID/nonce grammar、duplicate/unknown fields、depth/field/byte limits、golden digests、intent change/nonce exclusion、v1/v2 separation、reply correlation 與 result constraints。新增獨立 CI step 同時執行 OfflineIPCCodecTests 與 IPCContractTests，保留全套 CI。尚未執行真正 session binding/unknown session rejection、nonce 比對、sequence consumption/exhaustion、handshake、fuzz campaign、兩種 macOS 架構、transport-level size protection 或 production authorization。須在後續任務驗收；CI 通過不能宣稱完整 S01 或正式協定已完成。


## R02 — Offline Session Manager（fixture-only）

新增 HelperCore internal-only manager 與 server-created connection object identity。不得由 wire payload 指定 scope、connection identity 或驗證旗標。fixture harness 明確 simulation opt-in、提供 synthetic scope 與 monotonic time；正常 entropy 路徑以 Security.framework SecRandomCopyBytes 取得 48 bytes，前 16 形成 UUID v4、後 32 形成 nonce。亂數錯誤、長度錯誤、ID 或 nonce collision 拒絕。測試 seam internal，不提供 production authentication。

- 一條 connection 一次成功或開始亂數生成的 handshake；版本不符、容量不足可在同 connection 重試，但必須計入 rate budget。撤銷後不可重新 handshake；close 移除 connection。活躍上限 8 connection / 4 session。
- 全部狀態在同一 NSLock 序列化；reserve 前檢查時鐘、過期、global/per-connection rate、v2 codec、connection/session/nonce、scope、in-flight、requestID/sequence 與容量。未知或錯誤 session / nonce 撤銷該 session。Nonce 固定長度 XOR 累積比較，不宣稱 compiler constant-time guarantee。
- statusOnly / simulation / recoveryOnly 是 synthetic scope；recoveryOnly 只允許 recoveryLookup，不是 production recovery 授權。reserve 不 dispatch、不消耗序號；finish 必須使用相同 reservation object。admitted=true 僅代表 fixture volatile admission，消耗 sequence、保存該 session 的 requestID、更新 idle；admitted=false 表示已知沒有 admission，釋放 reservation。未來 coordinator 必須證明 durable prepare、dispatch 與 abort semantics，不能直接用這個 bool 當 production evidence。
- 序號不 wrap，UInt64.max completion 關閉 session；目前測試 pure sequence boundary helper，而非從 1 執行至 max。拒絕重複 ID、gap、舊序號及 concurrent pending；volatile request ID 集合 per session 上限 2048，不 eviction。這是保守 fixture 候選值，非 production retention；跨 session durable ID 防重放留待 R04。
- 每 connection 16/10s、global 64/10s；已註冊 connection 的 handshake/請求（含 malformed、拒絕）先算 global budget，再檢查 per-connection budget。未註冊 handle 不進 parser。register/close 是 fixture lifecycle API，非 IPC request。global history 不因 connection close 清除。
- idle 60s、absolute 900s，以 fixture 傳入 monotonic time；expiry 在下一次 time-bearing API 檢查，無背景 timer。時鐘回退、NaN、negative 或 infinity latch 並清除全部 connections；revokeAll 代表 logout、sleep/wake、policy/update 等 fixture event，清除 sessions/pending，仍禁止舊 handle 再開 session。沒有 OS 事件整合。
- 為有界 collision history，新 owner lifetime 最多 256 issued sessions，保留 ID/nonce 於記憶體，容量滿拒絕，不淘汰。Nonce 不在 log、diagnostic 或 disk；此設計僅供 fixture，正式安全清理/retention 未選定。新 manager 重新使用系統 entropy，沒有持久化 session generation、anti-rollback 或真正 daemon restart 證明。
- 新增 10 XCTest methods：explicit opt-in、system entropy、failure/collision、sequence/replay/busy/abort/stale reservation、cross-connection/nonce、scope、idle/absolute、capacity、malformed/global rate、revoke/clock fault、issued cap/fresh manager。專用 CI step 及全套 CI 待執行。
- R01 526 XCTest methods 與 3 golden vectors 均通過 CI #98。R02 仍未實作 transport handshake codec、實際簽章、global mutation single-writer、executor spy、durable admission、持久化 fault review、真機或 fuzz campaign。下一步 R03 mock coordinator；不得開放 production。


## R03 — Offline Single Writer Coordinator

- 新增 internal-only coordinator，獨占 private SessionManager，所有 entrypoints 在 coordinator NSLock 序列化，固定鎖順序 coordinator -> manager；沒有外部 callbacks、真實 executor 或 I/O 在鎖中。只有具體 counter-only mock executor spy；handoff 線性化點與 revoke/close 同鎖。不能宣稱 OS/hardware 原子授權。
- SessionManager 新增 commitPending / validateCommitted / observeTime，將 volatile admission 與 completion 分離；commit 前保留、commit 消耗 sequence 並保留 in-flight，finish 釋放 reservation，不可撤回已 committed reservation；max sequence 用內部 0 sentinel，完成後關閉 session。原本 R02 finish 路徑與 v1 保留。
- prepare 僅接受 mockOperation，先經現有 codec/nonce/scope/rate/sequence 驗證，再取得唯一全域 writer、保守消耗 request ID（256 筆 owner lifetime，不 eviction）及 sequence；busy/denied 不消耗 sequence，仍計 rate。跨 Session ID 重放在同一 coordinator lifetime 拒絕。非 durable admission，R04 需另實作持久化。
- 準備 -> dispatch -> ACK -> independent synthetic readback -> verified；ACK alone 不回報成功，readback mismatch/ACK failure/out-of-order readback 進 reviewRequired。匹配 exact token object（非 UUID）才可提交 synthetic evidence。成功 reply 使用 R01 correlation，無物理授權。
- revoke/close/expiry 在 handoff 前可證明尚未交付，保留已使用 ID 並釋放 writer；handoff 後進 reviewRequired、保留 writer，late ACK/readback 只留在原 operation、不得清除 review 或再次 dispatch。沒有 reset/recovery mutation API。Clock fault 拒絕所有新 admission；尚未實作真正 OS event、真機 readback、executor timeout、persistent recovery 或 production authorization。
- 新增 11 XCTest methods：two connections、busy and same-session pending、revoke-before-dispatch/dispatch-before-revoke、late evidence、denied=0 spy、ACK/readback failure、out-of-order、expiry/close、clock regression、實際 concurrentPerform prepare/race、global cap/replay。新增專用 CI step，完整回歸保留。R02 CI #99 536 tests success；R03 尚待本次 CI。下一步 R04 offline durable transaction/crash cuts，不自行選定 production store。


## R04 — Offline durable transaction / controlled reopen

R03 CI #100 成功，兩項 concurrentPerform 競態 regression 已核對實際 log。R04 增加 opt-in durable fixture 模式；原 R03 in-memory initializer 保留相容性。使用既有 PrivateFileStorage / FixtureDirectoryAdvisoryLock，固定 .offline-transactions.lock / offline-transactions.json；只支援 current-UID 0700 私有目錄與 0600 單一 regular checkpoint，不接 IPC path。由可信 fixture harness 明確 provisionNew 或 reopenExisting，並供應 expectedStoreID；reopen 缺檔/錯 ID/未知 schema/checksum/容量/損毀拒絕，不自動初始化。明確 provisioning 不是防刪檔或 anti-rollback proof；無獨立 freshness/host proof，不能自動用於 production。

- 單一 canonical JSON checkpoint 以 SHA-256 checksum、256 KiB、256 entries、連續 ordinal、唯一 requestID、typed intent digest 重算、phase/evidence invariant 保護。只保存 mock scenario 與固定 synthetic-baseline-v1 snapshot（不是原生電池設定或真實 restoration snapshot）；nonce/raw IPC 不落盤。無跨檔案交易假設。
- prepare 在 volatile sequence commit 前保存同一 record 的 request ID/intent/snapshot；dispatch marker 持久化後才 increment counter spy；ACK、readback/verified 持久化後才回覆 mockCompleted。每次 save 先比對最後確認 bytes，遺失或外部變動拒絕覆寫；不是 race-proof 同 UID 保護。儲存失敗鎖存 owner、撤銷 sessions，後續拒絕寫入或 handoff。
- Revocation pre-dispatch 先保存 abortedBeforeDispatch；dispatch 後保存 reviewRequired；late evidence 只補原交易不解除 review。Reopen prepared/dispatched/acknowledged/reviewRequired 一律阻擋 mutation，保留原 checkpoint，不重建 callback token、不重播；verified/aborted 歷史 ID 保留。此處「verified」僅為已存在可讀的 synthetic terminal checkpoint，不證明真實 fsync 或物理結果。
- 7 個新增 XCTest：explicit provision/reopen/lock、B/C/D controlled reopen cuts、terminal replay、B/C/D/E post-rename uncertainty injection、缺檔與外部改動、privacy/late evidence、unknown schema/oversize。復原測試為 object teardown/reopen；注入發生於實際 rename 後 directory fsync 前，不是真正 syscall failure 或 power loss。尚未做真正 subprocess SIGKILL、容量 256 的 durable 邊界與 orphan/semantic tamper 完整負向矩陣、原生 snapshot、persistent fault witness；列為 R04 尚未驗收條件，優先下一修訂補測，不得直接視 S04 全通過。
- 本次使用單一檔案 fixture storage，不選定 production engine、root directory、rollback policy 或正式 recovery owner policy。R05 原訂 recovery lookup 需待 R04 剩餘驗收完成；若 R04 需追加修訂，沿用 CG-P08-011 並順延 recovery 修訂編號。所有 production flags false。


## R05 — CI #101 fixture clock regression correction

- 基準 R04 commit `2c44ceb425b1cf3da4fd8816e54ace98846008f4`，CI #101 / Run ID `47636645093` / Job ID `146041264374` / Attempt 1 / Failure。
- Build 成功；實際 Unit tests log 顯示 `testVerifiedAndAbortedHistoryConsumesIDAcrossOwners` caught error `clockFault`（OfflineSingleWriterCoordinator.swift:134）。後續必要回歸包含 durable transaction 專用 step 均 skipped，不能當作成功。
- 根因：reopened owner 在 replay 驗證已使用 now=1；測試 helper input 固定以 now=0 register/open，下一次 input(c) 造成同一 owner 單調時鐘倒退，觸發既有 fail-closed clock fault，而非持久化 replay 判斷失效。新 owner 起始 now=0 可以，已啟動同一 owner 不可倒退。
- 修正 input helper 接受 now（預設 0 保留其他測試），重開後依 0 -> 1 -> 2 -> 3 時序驗證；跨 connection 使用資料必須精確拒絕 wrongSession，而非任意 error 即通過；增加兩項 clockFaultLatched=false assertions，保留跨 owner replay 與新交易成功驗收。
- 僅修改測試與文件，不變更 coordinator/session/storage、時鐘防護或 CI 條件。不將 CI #101 的失敗或 skipped 視為成功。
- R04 第一批仍待本次 CI 全數通過。原訂 subprocess SIGKILL、256 durable capacity、semantic tamper 等剩餘驗收順延至 R06；Recovery Query 再順延。五項功能驗收目標不變，R05 是同一任務的修訂，不是新增完成項目。


## R06 — 真實 subprocess crash 與 semantic validation

- R05 commit `f71f48d34add027e6770999195b0a924de613959`，CI #102 / Run ID `47638268486` / Attempt 1 / Success；61 steps、554 XCTest methods、0 failures。實際 log 確認先前失敗的 testVerifiedAndAbortedHistoryConsumesIDAcrossOwners 及七項 durable regression 全部成功。
- 新增 test-only XCTest child entrypoint：父程序透過 xcrun --find xctest 取得 executable，直接啟動選定 XCTest method；child 以獨立 private fixture directory 執行真實 coordinator 與既有 fsync/rename，於 prepared/dispatched/acknowledged/verified 四個 durable cut 完成後產生 PID+phase marker 並持有 owner lock。父程序要求 marker PID 等於 Process.processIdentifier、驗證第二 owner 被拒絕，向該 child 發送 SIGKILL，確認 uncaughtSignal/SIGKILL，再重開原 checkpoint。前三個未完成狀態必須 reviewRequired、verified 保留歷史 ID；每個 cut 都不得重播、重寫原 checkpoint 或開放 physical authority。未到 marker、非預期退出或逾時一律失敗；child 30s 有界，parent marker 15s 有界。普通 XCTest suite 的 entrypoint 無 child env 時不執行 child 工作；父測試無 skip/fallback。沒有新增執行檔 product、root 操作或 production API。
- 256 筆 durable transaction 全部寫入後重開，驗證第一筆 ID replay、新 ID capacity、checkpoint bytes 不變、無 storage fault/dispatch。容量測試使用原本每 10s 8 筆的 fixture monotonic clock，不放寬 rate 或 expiry。
- semantic tamper tests 用獨立 test envelope 重新計算有效外層 checksum，並先確認 baseline 重新編碼完全相同；拒絕 ordinal、digest、snapshot、ACK、readback、idle phase、非末筆未完成、duplicate ID（valid digest）、同 session 重複 sequence（valid digest）等九種不一致，確認未覆寫。Store 新增同 session sequence 嚴格遞增檢查，允許唯讀造成 gap；不是抗惡意重建完整一致 checkpoint 的保證。
- 新增 4 XCTest methods（包含 child entrypoint）；既有 dedicated durable regression filter 自動涵蓋，不修改 CI workflow。尚待 macOS CI 實際驗證 xctest 選擇器/程序終止/容量及 negative vectors；不宣稱本機已執行。SIGKILL cut 在 durable phase 完成之後，不是任意 syscall 中途斷電；未驗證真實 fsync failure、power loss、production store、rollback witness 或 native snapshot。Fixture S04 剩餘三類驗收待 CI；若成功下一步 R07 recovery-only query（原訂 R05 順延），五項功能計數維持原樣。


## R07 — Recovery-only query / fixture owner isolation

R06 commit `034c75bb2218b3acae5b203365de7ab14865bede`，CI #103 / Run ID `47639749801` / Attempt 1 / Success；61 steps success、558 XCTest methods、0 failures。實際 log 確認 testSubprocessSIGKILLAtFourDurableCuts、testDurableCapacitySurvivesReopenWithoutEviction、testResealedSemanticInconsistenciesAreRejected 在全套及 dedicated regression 均成功。S04 離線範圍完成，production storage/freshness/native snapshot/power-loss 仍未驗收。

- 選擇最小 fixture ownership policy：一個明確配置的 synthetic principal 擁有整個 isolated store，由可信 harness 保管 OfflineFixtureRecoveryOwner object capability，與 expectedStoreID 綁定；UUID 相同但不同 object 不授權。重新開啟時 harness 需重新提供同一授權配置；不聲稱持久化 OS 身分、真實多使用者隔離或防同 UID 攻擊。未配置 owner 不提供查詢。D04 正式 owner policy 未決。
- Recovery registration/open 與 query 採獨立 API，普通 register 禁止 recoveryOnly；共用 SessionManager connection/session/rate/clock/nonce/sequence 限制；requiredScope 在 rate accounting 後、處理 request identity 前檢查，普通 simulation/status scope 不可借用查詢 endpoint。RecoveryOnly 只允許 recoveryLookup，不能 prepare mutation。未授權錯誤不披露歷史。
- recoveryLookup.operationID 在此 candidate 使用既有 durable requestID；回覆只使用 R01 已定義結果：已 terminal（verified 或 abortedBeforeDispatch）為 syntheticHistory、未 terminal 為 reviewRequired、未知/不存在/無法信任 store 為 unavailable。syntheticHistory 僅代表歷史 terminal 紀錄存在，不區別成功或 abort，不是當前硬體結果。未實作 retention/expiry deletion，未知 ID 不代表從未執行；不新增 raw record/UUID/nonce/snapshot/ACK 值或枚舉接口。
- 每筆有效 query 只消耗 volatile session requestID/sequence，不消耗 durable mutation slot；reply 丟失後不得重用相同 sequence 或 requestID，可經 fresh session 查詢。query 路徑不調用 observe/invalidateActive/persist，避免因唯讀查詢觸發交易寫入；時鐘/expiry 仍由 SessionManager 檢查，後續 mutation endpoint 在 handoff 前處理失效。歷史查詢在 owner lock 下核對目前 checkpoint bytes 與 confirmed bytes；異常時 latch storage fault、撤銷舊 sessions，只提供 coarse unavailable。已 fault owner 可透過同等 fixture capability 建立新 recovery session，但不能解除 latch、重建紀錄或執行交易。
- 新增 8 XCTest methods：owner object/scope、無配置 owner、terminal history/lost reply/reopen、unresolved review lock、active expiry query 不寫入、changed checkpoint latch、post-rename uncertain coarse result、cross-session/nonce/expiry/revoke。專用 CI step 與既有完整 workflow 保留。R07 待 CI。五項功能驗收最後一項尚未完成；如通過再結案與剩餘 gate review，不將 S01/S06–S10 正式驗收、fuzz、雙架構、真實 signed XPC、root daemon、native control 標記完成。


## R08 — Integration security review and offline prototype close-out

- R07 commit `0eb33486d5297c4e9402345e0d3b1d8a175b6083`，CI #104 / Run ID `47642783385` / Attempt 1 / Success；62 steps success，566 XCTest methods、0 failures。實際 log 確認 8 個 OfflineRecoveryQueryTests 全部通過。
- R01–R07 離線候選原型五個範圍（codec、session、single writer、durable transaction、recovery query）均有對應成功 CI；R08 只做整合安全審查與結案記錄，不新增 transport 或 native execution。
- 現行 IPC v1 與 Offline IPC v2 完全分離。v2 只由內部 fixture tests 呼叫，沒有 XPC adapter；`ChargeGuardXPC` 目前只有 `AnonymousXPC` test endpoint。它限制 same-process PID/EUID、每 connection 一次請求，不做 code-signing identity authentication；狀態明確回報 `peerAuthenticated=false`、`hardwareControlAvailable=false`。
- `PeerAuthorization.productionScope()` 固定 denied。`SigningIdentity` 僅產生候選 requirement 字串，沒有 OS code-signing requirement enforcement。`ActiveUserPolicy.compare` 是純比較 helper，沒有 trusted console-user provider。不得將 anonymous fixture PID/EUID 或 OfflineFixtureRecoveryOwner object identity 當成 production identity。
- `ServiceManagementAdapter` 只讀取既有 SMAppService status，不呼叫 register/unregister。Repo 沒有 LaunchDaemon/LaunchAgent plist、entitlements、正式 helper service packaging、簽署/安裝流程；App Info.plist 的 `org.chargeguard.development` 是開發 bundle ID，不代表已核准 production Team ID/Bundle ID。
- Offline coordinator/store/manager 的狀態、時鐘與 recovery owner 都是同程序 fixture；checkpoint 為 current-UID 私有檔案 + advisory lock + atomic write/checksum。SHA-256 是資料一致性檢查，不是 MAC、簽章或 anti-rollback。沒有 root-owned production state、跨使用者/同 UID 惡意對手保護或外部 freshness witness。
- SIGKILL 測試在四個完整 durable phase marker 後殺死 child，驗證重新開啟與 fail-closed；不涵蓋 atomic rename/fsync 任意指令中途、突然斷電、真實磁碟故障、VM snapshot restore 或惡意回滾。256 筆容量與 256 KiB checkpoint 是 fixture 限制，不可直接套用 production。
- Recovery owner 是 harness 提供的 object capability，沒有 OS 認證或持久化身份；syntheticHistory 只代表存在 terminal fixture entry，合併 verified/aborted 語意，不表示硬體狀態。未知、缺失與 storage uncertainty 都回 unavailable；沒有保留期限、刪除/封存政策或可供使用者辨別 terminal outcome 的正式 UX。
- CI #104 僅在 `macos-15` runner 執行單一 workflow，沒有明確 arm64/x86_64 matrix；Package deployment target 是 macOS 13，但未在 macOS 13 實際執行。不能宣稱 Apple Silicon/Intel 雙架構或最低系統版本已驗收。尚無 fuzz campaign、TSan/ASan、正式簽署 XPC 整合或 hardware-control tests。
- 安全結論：P08-011 offline fixture prototype 可結案；production XPC、Helper、service registration、peer authentication、persistent root state、rollback protection、hardware control 均未實作且必須保持 denied。不得把本次 CI success 解讀為 production authorization 或電池控制功能完成。
- 後續需先由專案擁有者核准 production Team ID/Bundle ID、App/Helper signing model、LaunchDaemon vs SMAppService、privilege model、minimum macOS/Intel support、state ownership/rollback strategy、recovery retention/UX。未取得決策前只可進行文件/唯讀研究，不新增正式 listener、安裝服務或硬體寫入。
- 下一階段候選任務：CG-P08-012-R01 — Production XPC prerequisites and architecture decision record；範圍先整理決策與驗證計畫，不預設任何 signing identity、服務型態或硬體權限。
