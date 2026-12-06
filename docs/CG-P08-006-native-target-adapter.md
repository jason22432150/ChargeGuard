# CG-P08-006 — PowerUIAgent Native Target Adapter 邊界與 Mock Protocol
日期：2026-12-06。前置 CG-P08-005 commit 4d1c703b6e7a756a890f670742be7f10b123f3cc；CI #79 (47610400535) success。

## 1. 目標與範圍
本任務定義未來 Apple Silicon native charge-limit adapter 的 typed boundary，並新增 mock-only implementation。它不是 PowerUIAgent client，不讀寫 CFPreferences、不發 Darwin notification、不呼叫私有 framework、不連接 XPC/Mach service、不安裝 Helper、不寫 SMC/IOKit，也不改變真機設定。

正式介面分成三個互不替代的能力：
1. readTarget：讀取 target preference 與 registration 狀態。
2. registerTarget：提出新的 80–100% 使用者可見 target。
3. restoreOriginalTarget：精確恢復原始 preference，包括 key 原本不存在、feature 原本 disabled、原 target value。

單一 API ACK 不代表 target 已註冊；呼叫端必須取得新的獨立 readback，確認 preference state、registration state、host binding、backend revision 與 sequence 一致。任何 mismatch 都不能顯示成功。

## 2. Typed contract
新增 `NativeTargetAdapter` protocol：
- `readTarget(host:now:)` 回傳 `NativeTargetReadback`。
- `registerTarget(_:expectedCurrentState:basedOn:host:now:)` 只能使用剛取得、尚未過期且 sequence 未改變的 observation。
- `restoreOriginalTarget(_:expectedCurrentState:basedOn:host:now:)` 也必須有新的 observation，並要求目前狀態仍等於 ChargeGuard 最後成功套用的狀態。
- `NativeTargetAdapterDescriptor` 明確列出 backend ID/revision/source/capabilities/productionAvailable。
- `NativeTargetAcknowledgement` 只表示 mock adapter 接受操作；不是 readback，也不是物理結果。

Readback 與 ACK 都包含 host binding、backend ID/revision、source、monotonic sequence、時間戳。舊 observation、host 不一致、state 被外部修改、超過 10 秒、時鐘不遞增時 fail closed。

## 3. Target 與原始設定語義
- 新 target 僅允許 featureEnabled=true 且 targetPercent 80–100，對應 Apple 公開 System Settings 的使用者可見範圍；不沿用第三方工具研究的 10–99 私有值作為 Apple 官方契約。
- 原始 preference state 不套用 80–100 限制；restore 必須保留原始資料，包括 nil/absent、false/disabled 及原百分比。
- `featureEnabled=nil,targetPercent=nil` 表示 preference keys 原本不存在；restore 後不得把它轉成 false 或預設值。
- target=100 仍保留為使用者選擇值，不自行轉成 disabled；實際 OS 行為需後續實機證據。
- registration state 獨立於 preference value：registered / notRegistered / unknown。未知 registration 不可被視為成功或自動修復。

## 4. Version / firmware gate
`NativeTargetCompatibility` 只評估 OS + architecture gate：
- Apple silicon + macOS Tahoe 26.4+：candidate。
- Intel 或低於 26.4：blocked。
- 版本格式或 host 資料無法確認：unknown。
- firmwareGate 永遠為 unreviewed，因本專案尚未建立經實機驗證的 firmware allowlist。
- modelFamilyVerified、physicalMachineVerified、productionAdapterAvailable、executionAuthorized 固定 false。

candidate 只代表值得繼續研究，不是 native API 可用、PowerUIAgent 服務存在、private entitlement 可用、registration/readback/restore 已驗證或允許寫入。

## 5. Mock-only implementation
`MockNativeTargetAdapter`：
- 必須明確傳入 simulationAllowed=true；預設 false。
- 只在 process memory 中維護 fixture state，不持久化、不呼叫原生 API。
- 提供 normal、reject registration、registration readback mismatch、reject restore、restore readback mismatch 等 fault fixture。
- 每次 mutation 增加 sequence；mutation 後舊 observation 失效。
- 外部 state injection 僅供測試，驗證不會覆寫使用者/OS 修改。
- descriptor source=mock、productionAvailable=false；沒有 production adapter class 或 factory。

## 6. 測試與 CI
新增 NativeTargetAdapterTests，涵蓋：
1. OS/architecture candidate gate、Intel/舊 OS blocked、invalid version unknown、firmware unreviewed。
2. 三項能力獨立、production unavailable。
3. 未明確允許 simulation 時，read/register/restore 全部拒絕。
4. 讀回 preference 與 registration 狀態分離。
5. target 80–100 邊界與 disabled target 拒絕。
6. register 後獨立 readback；ACK mismatch 不得視為成功。
7. stale/superseded observation、host mismatch、外部狀態改變。
8. restore absent/disabled preference exact preservation。
9. restore readback mismatch、registration failure、restore failure。
10. strict monotonic clock 與 10 秒 observation expiration。
CI 只跑 fixture tests；沒有 PowerUIAgent 連線、private API、真機寫入、Helper 安裝或管理員授權。

## 7. 已知限制
- Adapter protocol 不證明 PowerUIAgent private schema 或服務行為穩定。
- firmware allowlist、machine family catalog、service registration evidence 尚未建立。
- mock adapter 不具跨程序 single-writer、durable replay protection 或 crash recovery；這些仍須 production XPC/Helper 完成。
- NativeRestorationCoordinator 是獨立 fixture state machine；此 adapter 尚未連接該 coordinator 或 production journal。
- Apple 官方 UI 的 Charge Limit 與第三方研究的 private PowerUIAgent target 不可視為同一 API contract。
- 所有 production capability 仍 denied；不提供任何 real adapter。

## 8. 下一步 CG-P08-007
建立 native target registration/readback/restore 的整合狀態機與持久化 ownership，將 adapter ACK 與獨立 readback 串接至 NativeRestorationCoordinator。仍先用 mock/fault injection 驗證所有 crash point、registration unknown、service restart、external preference change 與 restore mismatch；不連接 PowerUIAgent、不寫真機。只有後續 XPC、single-writer、firmware gate 與實體驗收授權全部完成，才可考慮真實 adapter。
