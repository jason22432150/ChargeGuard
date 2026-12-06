# CG-P08-007 — Native Target Registration / Readback / Restore 整合狀態機

日期：2026-12-06。前置任務 CG-P08-006；基準 Commit `d8cfe0c90838d6e0cedde35495415ee98be9efab`；CI #82（Run ID `47611618702`）成功。

## 1. 目標與範圍

將 CG-P08-006 的 `NativeTargetAdapter` mock protocol，與 CG-P08-003 的 `NativeRestorationCoordinator` fixture state machine 串接。此任務驗證完整註冊、獨立讀回、持續觀察與原始設定復原流程，以及每個中斷點的 fail-closed 行為。

本任務只接受 `MockNativeTargetAdapter`。不建立 production adapter，不連接 PowerUIAgent，不讀寫 CFPreferences，不發送 Darwin notification，不呼叫 private framework，不建立 Mach service，不安裝 Helper，不寫入 SMC/IOKit，也不修改真機電源設定。

## 2. 整合流程

狀態順序：

1. `captured`：先讀取 mock preference 與 registration，保存原始值、host binding、adapter identity、sequence 及 owner session ID。
2. `registrationPrepared`：先將 apply intent 持久化，之後才允許呼叫 adapter。
3. `registrationAcknowledged`：adapter ACK 必須與 operation、requested state、backend ID/revision、source、sequence 及時間一致；ACK 本身不代表成功。
4. `applied`：再次獨立讀取 adapter，確認 preference、registration 及 sequence 均符合 ACK，才確認套用。
5. `restorationPrepared`：再次獨立讀取目前值，只有仍等於 ChargeGuard 最後成功套用的狀態才準備復原。
6. `restorationAcknowledged`：保存 restore ACK；仍未代表原始設定已恢復。
7. `restored`：獨立讀回必須與原始 preference 完全相同，registration 也必須符合原始狀態，才完成交易。

任一 adapter 錯誤、ACK 不一致、registration unknown、readback mismatch、host/adapter identity mismatch、外部修改或 checkpoint 不一致，都進入 `reviewRequired`。不自動重試、不自動 rollback、不自動 restore。

## 3. 持久化與程序重啟

整合流程使用兩份獨立 checkpoint：

- `native-restoration.json`：由既有 `NativeRestorationCoordinator` 保存原始值、apply/restore phase、host binding 及 conflict。
- `native-target-session.json`：保存 adapter identity、persistent owner session ID、registration phase、ACK evidence、readback sequence 及 failure。

每個 side effect 前先保存 prepared phase；ACK 回來後先保存 ACK evidence；只有獨立 readback 驗證成功才推進至 applied/restored。兩份 checkpoint 在啟動時必須能以 snapshot ID 對應；缺失或不一致一律要求人工檢查。

任何未完成階段在程序重啟或 Helper service restart 後都不可 replay。即使 adapter 可能已經變更，也不猜測結果、不重新送出相同命令、不自動復原。只有已完成且兩份 checkpoint 都是 `restored` 才能正常重新開啟 session。

## 4. Ownership 與安全限制

- `ownerSessionID` 會持久化，作為交易歸屬與重啟診斷線索。
- `crossProcessOwnershipEnforced=false`：owner ID 不是 OS lock，也不能防止兩個 process 同時開啟同一資料夾。
- `PrivateFileStorage` 仍是既有 development-only、single-owner storage；尚未實作 P08-004 所要求的 root-owned state directory、exclusive `flock`、authenticated XPC session 與 durable replay ledger。
- `productionAdapterAvailable=false`、`physicalMachineVerified=false`、`executionAuthorized=false` 持續固定為 false。
- 不把 checksum 當成 authenticity，也不把 mock sequence 當成硬體 monotonic counter。

## 5. 測試與 CI

新增 `NativeTargetRestorationSessionTests`，涵蓋：

1. 預設拒絕非 simulation 執行。
2. 完整 registration → independent readback → observe → restore 流程。
3. 原始 preference keys absent 時精確恢復 nil。
4. captured、prepared、acknowledged、applied、restore-prepared 及 restore-acknowledged 各中斷點重啟後均要求 review。
5. 外部 preference 變更不被覆寫。
6. registration unknown 時拒絕 capture。
7. registration readback mismatch 進入人工檢查。
8. restore readback mismatch latch conflict，不重試。
9. adapter rejection 不自動 restore。
10. session checkpoint 損毀時拒絕載入。

CI 使用 macOS 15 runner 執行 Swift build、完整 unit tests 及 P08 整合 regression。全部使用 mock fixture；沒有 PowerUIAgent、private API、Helper 安裝或實機寫入。

## 6. 已知限制

- 兩份 checkpoint 不構成跨檔案原子交易；任何中斷造成的 phase 不一致都只能 fail closed。
- owner session ID 只提供持久化歸屬資訊，不提供跨 process lock。
- mock adapter 的 process-memory state 在程序重啟後不會保留；重啟測試驗證的是「禁止 replay」，不是模擬原生服務恢復。
- 尚未驗證真實 PowerUIAgent preference schema、registration 行為、服務生命週期、firmware allowlist、機型相容性或 Apple private entitlement。
- P08-004 production XPC security、single-writer 及 helper lifecycle 尚未落地；實體控制仍未授權。

## 7. 階段結論

CG-P08-007 完成的是 mock-only 整合狀態機與持久化 fail-closed 行為，不代表 native charge limit 可用，也不代表 ChargeGuard 已能控制真實電池。後續工作必須先完成 production XPC / single-writer / firmware / 實機證據等安全門檻，才可另行評估 production adapter。
