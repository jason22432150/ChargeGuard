# CG-P08-009 — Fixture Durable Replay Ledger

狀態：R01 規格定義完成（CI #88）；R02 核心完成（CI #89）；R03 CI #90 為測試編譯錯誤；R04 CI #91 為 Python subprocess 測試執行失敗；R05 已修正並通過完整 CI #92。原有 Fixture 回歸通過；R07 owner-level storage fault 修正通過 CI #96；Production 尚未實作。
日期：2026-12-06。
前置任務：CG-P08-008（CI #87，Run ID `47615766936`，Attempt 1，成功）。

## 1. 問題與目標

目前 `RequestSecurityGate` 將已接受的 Request ID 保存在 process-local Set。Helper process restart 後，Set 會清空；相同 Request ID 因而可能再次被接受。這是已確認的 fixture 限制，不能作為 production replay defense。

本任務建立 development/mock-only durable replay ledger，使已接受的 Request ID 在 Helper 重啟後仍不可重複使用，並保存 server-generated session ID、session generation 與遞增 logical sequence。

## 2. 範圍與安全界線

- 僅支援 macOS fixture / simulation，不建立 XPC production listener。
- 不安裝 Helper、LaunchDaemon，不要求管理員權限，不修改系統設定。
- 不連線 PowerUIAgent、不讀寫原生電池偏好設定、不執行實體充電控制。
- Production authorization、physicalMachineVerified、executionAuthorized 必須維持 false。
- 不把 fixture checksum、UID advisory lock 或 logical sequence 宣稱為防惡意竄改或硬體單調計數器。

## 3. 設計要求

1. 優先重用既有 `PrivateFileStorage` 的 directory-FD、`openat(O_NOFOLLOW)`、regular-file、owner、mode、link-count、atomic rename 與 fsync 保護。
2. 使用固定 fixture lock file，`flock(LOCK_EX | LOCK_NB)` 必須在讀取 ledger 前取得，且持有至 ledger owner 結束。
3. 只接受既有 0700 current-UID fixture directory；lock 與 checkpoint 檔案必須為 0600、current UID、regular file、link count 1。
4. checkpoint 使用 canonical JSON、schema version、SHA-256 checksum 與明確最大檔案大小；未知 schema、checksum mismatch、格式錯誤、檔案不安全或容量超限一律 fail closed。
5. 每次成功 admission 必須先原子持久化，再允許 RequestSecurityGate 呼叫 HelperService。若寫入失敗或結果不確定，gate 與共用 ledger owner 必須鎖存故障，不可執行 service 或重試同一 owner。
6. Request ID 永不淘汰；達到固定上限時拒絕新請求，不可清除舊 ID 以騰出空間。
7. Helper restart 後產生新的 server-side session ID，session generation 遞增；logical sequence 跨 restart 持續遞增。
8. Host binding 必須與 ledger 綁定；host mismatch 不可沿用舊紀錄。
9. 使用者輸入、電池序號、hardware UUID、PID/EUID、簽章資料不得放入 replay ledger；只保存最少必要的 request identity、command、session、sequence、host binding 與時間。
10. `RequestSecurityGate` 未配置 durable ledger 時，既有 process-local 行為必須維持相容；production scope 繼續 denied。

## 4. 建議資料模型

- Ledger：schemaVersion、ledgerID、hostBinding、sessionID、sessionGeneration、lastSequence、entries。
- Entry：requestID、sessionID、sequence、command、acceptedAt。
- Receipt：server-generated sessionID 與 sequence。
- 容量初始上限：256 entries；實作前需確認 256 KiB checkpoint 上限足夠，否則調整並以測試固定界線。

## 5. 測試與驗收

- 接受一筆 request 後重建 ledger，舊 Request ID 仍被拒絕。
- 新 session ID 不同、generation 遞增、logical sequence 延續。
- RequestSecurityGate 必須在 durable admission 成功後才呼叫 service。
- durable write 失敗、checkpoint corruption、schema mismatch、host mismatch、lock busy 時 fail closed。
- 同一 fixture directory 的第二個 ledger owner 無法同時取得鎖。
- 256 entries 後拒絕新 Request ID，且第一筆 ID 仍被辨識為 replay。
- 檢查 lock/checkpoint 權限、owner、link count 與資料最小化。
- 所有 production / physical-control flags 維持 false。
- 新增獨立 CI step，並執行完整既有 CI；不得跳過既有 P03–P08 regression。

## 6. 後續實作拆分

- CG-P08-009-R01：規格定義與威脅邊界文件（已完成）。
- CG-P08-009-R02：建立 ledger codec、資料模型、fixture lock/store 與獨立單元測試（已完成，CI #89 成功）。
- CG-P08-009-R03：整合 RequestSecurityGate，保證 durable commit-before-dispatch 與 fail-closed（已提交；CI #90 Unit Tests 因測試 assertion 的 Swift Key Path 跳脫錯誤而失敗，Build 成功）。
- CG-P08-009-R04：修正 assertion、補跨程序 lock regression、增加專用 CI step（本次修正）。
- 任一修訂失敗時沿用 CG-P08-009 任務編號，增加 R 編號；不可跳過失敗 CI。

## 7. Production 尚缺項目

Fixture ledger 不等於 production replay defense。正式啟用前仍需 authenticated XPC code-signing enforcement、root-owned state directory、唯一 launchd daemon、可靠的跨程序 ownership、server-issued authenticated session nonce、client sequence validation、durable operation journal、真機故障復原演練與全部 physical-control gates。


## R02 驗收紀錄

- CI #89｜Run ID `47618363939`｜Attempt 1｜成功
- Commit：`2cd396176dde0fedcec91af6939c50d2b8c208fb`
- Build、Unit Tests、P03–P08 regression 全部成功。


## R03 驗證結果與 R04 修正

- Commit：`b62f0350c2a3b1905b250df7f8a96e1e46542673`
- CI #90｜Run ID `47618879251`｜Attempt 1｜Unit Tests 失敗。
- 根本原因：測試中的 Swift Key Path 多了一層跳脫，編譯器回報 `expected expression path in Swift key path`；Build 成功。
- R04 改用明確的 `filter { $0.event == ... }`，並增加第二個 OS Process 嘗試取得 Ledger lock 的回歸測試。


## R05 — CI #90/#91 根因修正

- CI #90、#91 的 Unit Tests 均未通過，故不可視為驗收完成。
- 改用明確的 `reduce(into:)` audit assertion。CI #90 的 Swift Key Path 編譯錯誤已由 R04 修正；CI #91 已成功編譯並執行單元測試，失敗並非 filter closure 編譯問題。
- 修正 Python subprocess script 的 newline separator：由字面反斜線加 n 改為真正換行，否則 Python 會把整段 script 當成單行而無法正確解析。
- 移除不必要的 mutable optional ledger 測試變數，避免無效狀態與 warning。
- 本修訂僅修正測試與驗證程式，不放寬安全檢查。


## R05 最終驗收紀錄

- Commit：`4aace3579dfa49ba57a0894864bdd3c217c5eadc`
- Commit Title：`[CG-P08-009-R05] fix: repair replay ledger regression tests`
- CI #92｜Run ID `47619665219`｜Attempt 1｜Success
- Workflow：`CG-P01 macOS read-only CI`，Branch：`main`，Event：`push`。
- Build、Unit Tests、全部既有 P03–P08 回歸均成功。
- 專用 `P08 durable fixture replay ledger regression` 成功。
- 專用 `P08 fixture session advisory ownership lock regression` 成功。
- CI #90/#91 保留為歷史失敗紀錄，不以後續成功覆寫其狀態。
- CG-P08-009 fixture/simulation 範圍驗收完成；不代表 production replay defense、XPC peer authentication 或實體控制已完成。


## 歷史 CI #91 根因更正與後續缺口（P08-010-R02 審查）

- CI #91 / Run ID `47619110312` / Job ID `145985917861` 實際 log：`testLedgerOwnershipLockBlocksIndependentProcess` 執行 Python 時出現 `SyntaxError: unexpected character after line continuation character`；exit status 為 1 且 stdout 未出現 blocked。513 tests、2 failures，非 Swift 編譯失敗。
- R05 修正 newline separator 後 CI #92 成功；R06 結案文件 CI #93 成功。歷史失敗紀錄不變。
- 靜態審查另發現 DurableRequestReplayLedger 本體未在 store.save error 後 latch；現有 RequestSecurityGate 的 latch 只保護該 gate。需防止 shared ledger 被其他 gate 或 direct admit 重試而以舊記憶體狀態覆蓋不確定的 durable record。
- 新增待辦 CG-P08-009-R07：owner-level storage fault latch 與 fault-injection regression。此缺口尚未以實際故障注入重現；CI #92/#93 的成功不能證明此分支已安全。既有 fixture regression 已通過，但此新增驗收條件未完成；production 仍 denied。優先於 P08-010-R03。


## R07 — Owner-level storage fault latch

前置 P08-010-R02 文件 CI #95 / Run ID `47630082084` / Attempt 1 / Success。R07 修正 R02 發現的 fixture 缺口，非 production 功能。

- `DurableRequestReplayLedger.admit` 在既有 NSLock 內鎖存任意 save error，後續所有 admission 一律 storageFailure；即使其他 gate 或直接 caller、磁碟障礙已解除，也不得重寫 checkpoint。仍保留 advisory owner lock 至 owner 結束。沒有 reset API。
- `storageFaultLatched` 暴露 fixture diagnostic；fault 時 lastSequence/acceptedCount 僅代表最後確認的記憶體紀錄，不代表 disk 最新狀態。沒有成功 receipt 或 service admission；若 rename 已完成，disk 可能已有保守消耗的 ID。
- Encode 也執行 256 KiB 上限，維持既有 schema/容量與讀取驗證；未變更預設 IPC v1 或 production scope。
- Regression：以私有暫存目錄中的 directory obstruction 觸發真實 rename failure，恢復原檔後 gate B/direct caller 必須仍拒絕，checkpoint bytes/sequence 不變；重開 owner 驗證舊 ID。
- Regression：internal-only seam 在實際 rename 成功之後、directory fsync 之前回報 commitUncertain。這是故障注入，不是真實 fsync syscall 故障或 power-loss 測試。無法由 IPC 或公開 initializer 觸發；預設仍執行真實 fsync。確認後續 gate/direct admission 不可覆寫新 checkpoint；受控重開後保留 surviving ID/sequence。
- Regression：未知 schema、oversized checkpoint 不可重建或覆寫；256-entry checkpoint 不超過既有上限。Gate failure response 與 audit 無 accepted event 驗證拒絕 admission；現有 immutable mock service 未加入獨立 executor spy。
- Fixture owner latch 只在該 object lifetime 生效；重開會重新驗證可讀 checkpoint、輪替 session、保留已存在的 ID。不能證明 checkpoint 是最新版本，不能宣稱抵抗刪檔、惡意 rollback、實體斷電、同 UID 敵對程序或真正 daemon crash。Production persistent fault/review 與跨檔案交易一致性仍未實作。
- 完整 CI #96 與既有專用 DurableRequestReplayLedgerTests step 通過；不新增 dependency、不變更系統權限，不安裝 Helper 或開放硬體控制。


## R07 驗收紀錄

Commit `bc0db5ee117394bfd69f37284c80be6e6d6f4b59`，CI #96 / Run ID `47630732249` / Attempt 1 / Success，main push，CG-P01 macOS read-only CI。57 steps success；516 XCTest methods，0 failures；新增三項測試及專用 ledger regression 成功。Owner lifetime fault latch 已驗收；production persistent recovery、實際 fsync 故障、斷電與真實 daemon crash 未驗證。P08-010-R03 可接續離線設計審查。
