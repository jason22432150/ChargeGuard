# CG-P02-008 — P02 純策略階段驗收
前置 CI #14 (47330251696) success。此 commit 的 CI 為新增驗收證據，尚不得用此文件宣稱 CI 已通過。
## 模擬合約
ScenarioRunner 使用固定時間、內建 mock snapshot、scripted MockExecutor feedback 與 SafetyCoordinator；不讀真機、不 sleep、不使用 random 或系統時計、不安裝 helper、不呼叫 IOKit/SMC。Executor 只回覆 fixture 指定的 ACK/失敗/錯 ID，readback 由獨立 fixture 提供；不是物理電池模擬或真正執行器。報告 schemaVersion=1，所有 executionAuthorized=false。--simulate list/all/SCENARIO 為互斥 CLI；all/single 輸出報告陣列，0=所有期望與 invariant 通過，1=驗收或輸出錯誤，2=參數錯誤。expected fault 屬測試成功，不代表實際復原成功。
## 情境
hysteresis (5 steps), dischargeRecovery (7), thermalConflict (4), recoveryTimeout (8), sleepWake (9), thermalEscalation (4)，共 37 個固定步驟。每步核對 intent/status，指定步驟核對 reason；通用 invariant：不授權真機、fault 不發命令、熱限制不得 allow/discharge、restore 必須有 attempt、attempt ID 遞增且次數有限、低電量禁止 forceDischarge、asleep/awaitingFreshSample 不操作、fault 不自動解除。新增 6 XCTest 方法與 CLI smoke/determinism tests。
## 需求追蹤（部分覆蓋，不是實機驗收）
| 需求 | 測試證據 | 待驗收 |
|---|---|---|
| BAT-001–003,005–006,008,010,012 | PolicySettingsTests / ChargeHysteresisTests / hysteresis | UI、實際控制與充電遲滯 |
| BAT-007,013–015 | ActiveDischargeTests / SafetyCoordinatorTests / dischargeRecovery | 真實連接、寫入、原子復原、實機 |
| BAT-009 | LowBatteryRecoveryTests | 提醒呈現、去重、通知 |
| BAT-016,018–029 | P01 BatteryTests / BatteryDetailsTests / DiagnosticsTests | 真實容量/健康/溫度/功率、UI |
| BAT-030 | P01 部分時間模型 | unlimited/unknown 區分 |
| BAT-031–037,040 | ThermalPolicyTests / thermalConflict / thermalEscalation | 感測資格、通知與實體熱保護 |
| BAT-041–046 | SleepPolicyTests / sleepWake | macOS 事件與 sleep/合蓋實機 |
| BAT-086–095,108 | RecoveryController/SafetyCoordinator 模擬復原 | Helper、IPC、持久化、重啟、卸載、實際故障復原 |
| BAT-096–102,105–107 | P01 診斷與事件合併 | 平台、雙架構、使用者切換與效能實測 |
| 其他 BAT | README 候選需求 | 未開始或待決，不計為完成 |
## P02 exit criteria
P02-001–008 純策略軟體交付以此 commit CI success 為準；實機完全另計。普通 allow/inhibit/forceDischarge 仍為 desired intent，沒有可信執行 ACK；restoreSystem 未整合；session/generation/clock 由模擬呼叫者提供，非安全授權；thermal escalation/fault 不等同物理保護；無持久化復原紀錄、跨重啟信任或真實 scheduler。P03 可先實作 mock-only IPC/schema、權限與 helper lifecycle 合約；不可藉 P02 驗收啟用真實硬體。P04 才逐機型驗證能力及 restore 路徑。
