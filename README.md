# ChargeGuard — 電池守護者

macOS 原生電池健康監測、充放電管理及熱保護工具。

正式倉庫：https://github.com/jason22432150/ChargeGuard
預設分支：main

## 專案目標

以獨立實作方式，參考 Battery（Mac App Store ID 6476085628）的公開功能研究，建立可追蹤、可測試、安全的 macOS 電池管理工具。前期研究拆分為 BAT-001 至 BAT-108；這些是候選需求與相容性項目，不是 108 個已實作或獨立的功能。原廠實作與硬體行為尚未經本專案驗證。不得複製原廠專有程式碼、圖示或品牌資產。

## 功能需求基準（全部待驗證／實作）

| ID | 候選需求 |
|---|---|
| BAT-001 | 充電控制總開關 |
| BAT-002 | 自訂充電上限（參考範圍 15–100%） |
| BAT-003 | 自訂放電下限（參考範圍 10–90%） |
| BAT-004 | 雙滑桿控制 |
| BAT-005 | 達上限停止充電 |
| BAT-006 | 允許區間自動充電 |
| BAT-007 | 外部供電 |
| BAT-008 | 減少反覆充放電 |
| BAT-009 | 低電量提醒 |
| BAT-010 | 低於下限自動充電 |
| BAT-011 | 充電區間視覺化 |
| BAT-012 | 超過上限保持電量 |
| BAT-013 | 主動放電 |
| BAT-014 | 放電至指定上限 |
| BAT-015 | 達目標恢復外部供電 |
| BAT-016 | 電池百分比 |
| BAT-017 | 電量進度條 |
| BAT-018 | 目前容量 |
| BAT-019 | 設計容量 |
| BAT-020 | 滿充容量 |
| BAT-021 | 電池健康度 |
| BAT-022 | 循環次數 |
| BAT-023 | 即時溫度 |
| BAT-024 | 充電功率 |
| BAT-025 | 放電功率 |
| BAT-026 | 預估充滿時間 |
| BAT-027 | 預估剩餘時間 |
| BAT-028 | 電源來源 |
| BAT-029 | 充電狀態 |
| BAT-030 | 外部供電時的剩餘時間狀態 |
| BAT-031 | 熱保護開關 |
| BAT-032 | 自訂最高溫度 |
| BAT-033 | 即時溫度監測 |
| BAT-034 | 充電過熱判斷 |
| BAT-035 | 過熱停止充電 |
| BAT-036 | 充電過熱提醒 |
| BAT-037 | 放電過熱提醒 |
| BAT-038 | 今日不再提醒 |
| BAT-039 | 次日恢復提醒 |
| BAT-040 | 提醒與保護分離 |
| BAT-041 | 休眠充電策略 |
| BAT-042 | 休眠保持現狀 |
| BAT-043 | 休眠停止充電 |
| BAT-044 | 喚醒重新判斷 |
| BAT-045 | 休眠與上限策略優先順序 |
| BAT-046 | 合蓋休眠相容性 |
| BAT-047 | 固定預設選單列圖示 |
| BAT-048 | 動態電池圖示 |
| BAT-049 | 電池與百分比 |
| BAT-050 | 電池與剩餘時間 |
| BAT-051 | 隱藏選單列圖示 |
| BAT-052 | 彩色模式 |
| BAT-053 | 非彩色模式 |
| BAT-054 | 充電閃電圖示 |
| BAT-055 | 外部電源圖示 |
| BAT-056 | 圖示即時更新 |
| BAT-057 | 點擊展開面板 |
| BAT-058 | 下拉電池詳細資料 |
| BAT-059 | 選單列切換充電控制 |
| BAT-060 | 選單列調整上下限 |
| BAT-061 | 偏好設定入口 |
| BAT-062 | 插件卸載入口 |
| BAT-063 | 多顯示器相容性 |
| BAT-064 | 深色及明亮模式 |
| BAT-065 | 選單列與設定同步 |
| BAT-066 | MagSafe LED 相容性 |
| BAT-067 | 達上限綠燈 |
| BAT-068 | 超過上限綠燈 |
| BAT-069 | 登入自動啟動 |
| BAT-070 | 自動啟動開關 |
| BAT-071 | 自訂語言 |
| BAT-072 | 跟隨系統語言 |
| BAT-073 | 啟動及顯示設定 |
| BAT-074 | 自訂控制設定 |
| BAT-075 | 電池與控制設定 |
| BAT-076 | 說明提示 |
| BAT-077 | 設定頁電池資訊 |
| BAT-078 | 設定頁上下限控制 |
| BAT-079 | 設定頁充電控制開關 |
| BAT-080 | 操作教學 |
| BAT-081 | 原廠其他 App 入口（是否需要待決） |
| BAT-082 | 聯絡入口 |
| BAT-083 | 原廠帳號登入（是否需要待決，不採用原廠帳號） |
| BAT-084 | 版本資訊 |
| BAT-085 | 問題回報 |
| BAT-086 | Helper 安裝 |
| BAT-087 | Helper 缺失提醒 |
| BAT-088 | Helper 更新提示 |
| BAT-089 | Helper 卸載 |
| BAT-090 | 獨立背景進程 |
| BAT-091 | launchd 服務 |
| BAT-092 | 背景權限管理 |
| BAT-093 | 重啟服務啟動 |
| BAT-094 | 異常修復流程 |
| BAT-095 | 前端及背景程式協作 |
| BAT-096 | Intel MacBook 相容性 |
| BAT-097 | Apple Silicon MacBook 相容性 |
| BAT-098 | 舊版 macOS 10.15 相容性研究（非承諾） |
| BAT-099 | macOS 15 相容性研究 |
| BAT-100 | macOS 26 相容性研究 |
| BAT-101 | macOS 27 相容性研究 |
| BAT-102 | 多使用者切換 |
| BAT-103 | 系統充電策略衝突提示 |
| BAT-104 | 選單列頻繁切換穩定性 |
| BAT-105 | CPU 使用最佳化 |
| BAT-106 | 記憶體使用最佳化 |
| BAT-107 | 介面反應速度 |
| BAT-108 | 閃退及異常退出處理 |

## 初步架構（提案，尚未定案）

- ChargeGuard.app：原生選單列、偏好設定、通知、診斷。
- ChargeGuardCore：資料模型、純策略引擎、模擬測試。
- BatteryMonitor / PowerSourceMonitor：唯讀監測、事件及有效性檢查。
- IntelBatteryBackend / AppleSiliconBackend：隔離硬體差異，依機型能力明確啟用。
- ChargeGuardHelper：獨立最小權限背景服務、驗證 IPC、安裝更新及卸載。
- ThermalController / SleepWakeController / ChargingController / DischargeController / MagSafeController：控制子系統。
- SettingsStore / Localization / Diagnostics：本機設定、繁體中文及診斷。
- 技術候選：Swift、AppKit / SwiftUI、IOKit、ServiceManagement、XPC。最低部署版本、授權、發行方式待決。
- CLI（chargeguard-cli）已提供唯讀監測、診斷與內建純模擬情境，無硬體控制。

## 安全與驗收原則（初步提案）

- 先唯讀監測、模擬後端與單元測試；真實充放電寫入需經逐機型驗證及明確啟用。
- 不要求停用 SIP、FileVault 或其他系統安全機制。
- 不以未知 SMC key 寫入試探；底層控制介面需有來源、能力檢查與可重現證據。
- 不覆蓋電池韌體安全保護；感測資料缺失、過期、服務異常時停止強制操作並嘗試安全恢復系統管理。
- 設計充放電遲滯、低電量保護、超溫保護、休眠喚醒及崩潰復原。不可聲稱關機或完整休眠時保證充電上限。
- 真實硬體測試與 CI 模擬測試分離；CI 不執行硬體寫入或安裝高權限服務。
- 不將未知值顯示為零；容量、健康度、功率及時間的單位與來源需有明確定義。
- 預設不需要帳號或上傳電池資料；原廠登入、其他 Apps 推廣僅保留需求追蹤，是否實作待決。
- 每階段記錄需求 ID、測試證據、未完成項目及風險。CI / commit 標題使用任務編號，例如 CG-P01-001。

## 開發路線（暫定）

| 階段 | 內容 | 狀態 |
|---|---|---|
| CG-P00 | 倉庫初始化、需求基準、技術可行性規劃 | 需求基準已建立；技術驗證待完成 |
| CG-P01 | 原生專案骨架、唯讀監測、模擬後端、單元測試與 CI | 軟體基礎 CI #4 通過；實機待驗 |
| CG-P02 | 純策略引擎與安全狀態機 | 純策略與情境驗收 CI #15 通過；實機待驗 |
| CG-P03 | Helper、IPC、權限及生命週期 | 模擬基礎 CI #26 通過；正式 Helper 待驗 |
| CG-P04 | Intel / Apple Silicon 硬體控制可行性與實機驗證 | 軟體基礎 P04-001～010 CI #38 通過；實機控制未驗收 |
| CG-P05 | 熱保護、睡眠喚醒、通知、MagSafe | 軟體基礎 P05-001～010 CI #49 通過；實體控制未驗收 |
| CG-P06 | 選單列、設定、在地化 | 軟體基礎 P06-001～010 CI #60 通過；實機 GUI 待驗收 |
| CG-P07 | 整合測試、封裝、卸載、發行 | 軟體回歸與開發版整合證據 CI #82 通過；GUI 人工與實機驗收仍待完成 |
| CG-P08 | 原生控制研究與安全閘門 | P08-001～009 fixture/唯讀 regression 通過；P08-010 production session 設計 CI #94/#95/#97 通過；P08-011 離線候選原型 R01～R07 CI #98～#104 通過、R08 CI #105 通過；P08-012-R01 CI #106 通過、R02 CI #107 通過、R03 CI #108 通過；P08-013-R01 CI #109 通過；P08-013-R02/R03 CI #110/#111 修正後；P08-013-R04 CI #112 通過；P08-013-R05 background-session ownership、cross-user replay 與 external-change conflict tests 已提交，等待 CI；Production XPC、正式 Helper、簽署/安裝與實機控制仍 denied |

## 研究來源與限制

- https://apps.apple.com/cn/app/id6476085628?mt=12
- https://aodo365.com/battery.html
- https://aodo365.com/battery1.html
- https://www.better365.com/h-nd-205.html

以上為先前公開資料研究的來源入口；本次倉庫初始化未重新查證每一項。原廠二進位、Helper 安裝包、IPC、SMC keys、最新版介面及不同機型行為尚未獨立驗證。歷史圖表、充電排程、暫時充至 100%、資料匯出、遠端控制等額外功能不屬於已確認原廠功能，未來另行評估。

目前已具備 SwiftPM 唯讀 CLI、模擬監測、診斷與 CI（P01 CI #4 通過）；P02 純策略、安全協調器及情境驗收 CI #15 通過；P03 已提交版本化 IPC、匿名 XPC、模擬安全 Runtime、設定及操作紀錄、所有權與維護互斥；尚無正式背景服務。已具備唯讀圖形介面；尚無實際充放電寫入或實機硬體驗證。詳見 [P02-008](docs/CG-P02-008-acceptance.md) 與 [P03-010](docs/CG-P03-010-acceptance.md)。

### 純模擬 CLI

- `swift run chargeguard-cli --simulate list`：列出內建情境。
- `swift run chargeguard-cli --simulate all`：執行全部情境，輸出可重現 JSON；不讀取真機，不修改電源設定。
- `swift run chargeguard-cli --simulate sleepWake`：單獨驗證休眠復原情境。

### P04 硬體研究

- [CG-P04-001 技術研究與實機驗收門檻](docs/CG-P04-001-hardware-research.md)
- macOS 27 Apple Silicon 優先研究原生管理與唯讀能力；不同 OS build/機型不可互相推定。尚未導入任何第三方程式碼或控制指令。

- `swift run chargeguard-cli --hardware`：輸出唯讀硬體識別、候選後端與能力證據 JSON，不授權硬體操作。
- `swift run chargeguard-cli --hardware --mock holding`：以模擬電池資料驗證相容性輸出；仍讀取本機 HostIdentity 作診斷，但不將模擬證據綁定到真機。
- [CG-P04-002 相容性矩陣](docs/CG-P04-002-hardware-compatibility.md)

- [CG-P04-003 硬體後端介面](docs/CG-P04-003-hardware-backend.md)：唯讀、模擬及獨立讀回；原始 CI #29 通過，回歸補強另驗，無實體控制。

- `swift run chargeguard-cli --smc-diagnose`：只查 AppleSMC 服務是否註冊，不讀 SMC key、不寫入。
- `swift run chargeguard-cli --smc-diagnose --mock`：固定模擬溫度解碼；不探測真實服務，不用於熱保護。
- [CG-P04-004 SMC 唯讀診斷](docs/CG-P04-004-smc-diagnostics.md)

- `swift run chargeguard-cli --apple-silicon-diagnose`：Apple Silicon 專用唯讀診斷；其他平台安全 fallback，無原生限制讀寫或 SMC key 存取。
- [CG-P04-005 Apple Silicon Backend](docs/CG-P04-005-apple-silicon-backend.md)

- `swift run chargeguard-cli --intel-diagnose`：Intel 唯讀診斷，T2/non-T2 精確機型研究分類（非晶片實測），其他環境 fallback。
- [CG-P04-006 Intel Backend](docs/CG-P04-006-intel-backend.md)

- [CG-P04-007 模擬充電交易](docs/CG-P04-007-charging-transaction.md)：串接策略、持久化、具體 mock backend 與雙重讀回；不啟用實體控制。

- [CG-P04-008 模擬放電與供電復原](docs/CG-P04-008-discharge-cycle.md)：scripted SOC、journal/ACK/readback、熱及低電量限制；沒有實體放電。

- [CG-P04-009 模擬系統管理交還](docs/CG-P04-009-system-handover.md)：獨立 restoreSystem 持久化交易、明確 systemManaged 讀回、終止所有權；仍不開放真實控制。

- `swift run chargeguard-cli --hardware-acceptance`：統一唯讀實機調查；僅收集診斷及未滿足的控制門檻，不是授權或實機通過證明。
- [CG-P04-010 階段驗收與實機採樣](docs/CG-P04-010-acceptance.md)

### P05 熱保護

- `swift run chargeguard-cli --thermal-diagnose`：只讀溫度候選與來源，不提供實體熱控制。
- `swift run chargeguard-cli --thermal-diagnose --mock`：固定明確模擬溫度及獨立 SMC 解碼 fixture，不讀真機。
- [CG-P05-001 溫度證據與可信度](docs/CG-P05-001-thermal-evidence.md)

- `swift run chargeguard-cli --thermal-sample`：單次唯讀溫度採樣視窗與有效性報告，不啟動背景監測或控制。
- [CG-P05-002 溫度採樣管理](docs/CG-P05-002-thermal-sampling.md)

- [CG-P05-003 模擬充電過熱保護](docs/CG-P05-003-charging-thermal.md)：採樣 session、熱策略、持久化交易及 mock readback；未開放實體控制。

- [CG-P05-004 模擬放電過熱保護](docs/CG-P05-004-discharge-thermal.md)：採樣隔離、受限供電復原、復原期間證據中斷鎖定；不啟用實體控制。

- [CG-P05-005 模擬降溫及充電恢復](docs/CG-P05-005-cooldown.md)：同一 Runtime 的持續觀測、顯式 fixture evidence 更新、熱 hold 與恢復交易；未開放實體控制。

- `swift run chargeguard-cli --notification-preview --mock`：固定模擬通知決策，不發送通知或請求授權。
- [CG-P05-006 通知管理](docs/CG-P05-006-notifications.md)

- `swift run chargeguard-cli --watch --thermal --count 2`：合併唯讀電池/溫度觀測（沿用同一份快照），休眠失效、喚醒重採樣；不啟用控制。
- [CG-P05-007 休眠喚醒監測整合](docs/CG-P05-007-sleep-monitoring.md)

- [CG-P05-008 模擬休眠充電策略](docs/CG-P05-008-sleep-charging.md)：休眠前交易、受限供電復原與喚醒重新評估；不接入真實休眠控制。

- `swift run chargeguard-cli --magsafe-diagnose`：有限機型接頭目錄及唯讀能力；不偵測實際線材或 LED。
- `swift run chargeguard-cli --magsafe-preview --mock`：BAT-067/068 綠燈偏好模擬，無寫入。
- [CG-P05-009 MagSafe 相容性與 LED](docs/CG-P05-009-magsafe.md)

- [CG-P05-010 階段驗收與 P06 UI 交接](docs/CG-P05-010-acceptance.md)

### P06 原生 App

- `bash scripts/build-dev-app.sh`：編譯 GUI 並建立獨立本機開發用 `.app`，輸出路徑；不安裝、不啟動、不要求 sudo。
- [CG-P06-001 原生選單列 App 骨架](docs/CG-P06-001-app-shell.md)

- [CG-P06-002 即時監測 ViewModel](docs/CG-P06-002-presentation-model.md)

- [CG-P06-003 選單列圖示](docs/CG-P06-003-menu-bar.md)

- [CG-P06-004 電池詳細資訊面板](docs/CG-P06-004-battery-panel.md)

- [CG-P06-005 外觀偏好與安全隱藏](docs/CG-P06-005-appearance-preferences.md)

- [CG-P06-006 充放電策略模擬設定](docs/CG-P06-006-policy-preview.md)

- [CG-P06-007 通知模擬偏好與權限查詢](docs/CG-P06-007-notification-preview.md)

- [CG-P06-008 MagSafe LED 模擬偏好](docs/CG-P06-008-magsafe-preferences.md)

- [CG-P06-009 多語言與使用引導](docs/CG-P06-009-localization.md)

- [CG-P06-010 GUI 整合驗收與 P07 交接](docs/CG-P06-010-acceptance.md)

- [CG-P07-001 唯讀實機驗收工具與矩陣](docs/CG-P07-001-readonly-qualification.md)

- [CG-P07-002 本機開發封裝與完整性](docs/CG-P07-002-dev-package.md)

- [CG-P07-003 GUI 人工驗收程序與紀錄](docs/CG-P07-003-gui-acceptance.md)

- [CG-P07-004 唯讀監測與休眠喚醒驗收](docs/CG-P07-004-monitor-acceptance.md)

- [CG-P07-005 唯讀監測效能測量](docs/CG-P07-005-performance.md)

- [CG-P07-006 通知權限與登入項目驗收](docs/CG-P07-006-system-integration.md)

- [CG-P07-007 簽署與發行安全檢查](docs/CG-P07-007-release-security.md)

- [CG-P07-008 實體控制能力缺口與安全門檻](docs/CG-P07-008-control-eligibility.md)

- [CG-P07-009 開發版安全移除與偏好復原](docs/CG-P07-009-recovery.md)

- [CG-P07-010 唯讀開發版整合驗收與後續交接](docs/CG-P07-010-dev-acceptance.md)

### P08 原生控制研究與安全閘門

- [CG-P08-001 原生硬體控制技術研究](docs/CG-P08-001-native-control-research.md)
- `swift run chargeguard-cli --firmware-diagnose`：唯讀收集 allowlist 韌體/OS Loader/晶片候選證據，不輸出序號或 UUID。
- [CG-P08-002 Firmware 與硬體能力鑑別](docs/CG-P08-002-firmware-evidence.md)
- [CG-P08-003 原始設定保存與安全復原](docs/CG-P08-003-native-restoration.md)：fixture-only 狀態機，尚無原生 preference 讀寫。
- [CG-P08-004 Production XPC 身分驗證與單一寫入者](docs/CG-P08-004-production-peer-security.md)：安全設計與 parser/mock regression，production XPC 仍 denied。
- `swift run chargeguard-cli --controller-diagnose`：唯讀列出控制器狀態可觀測性、電源狀態矛盾與 capability evidence，不掃描第三方程序、不修改設定。
- [CG-P08-005 電池控制器衝突偵測與能力隔離](docs/CG-P08-005-controller-conflicts.md)
- [CG-P08-006 PowerUIAgent Native Target Adapter 邊界與 Mock Protocol](docs/CG-P08-006-native-target-adapter.md)：只有 mock protocol，沒有私有 API 或實機寫入。
- [CG-P08-007 Native Target Registration / Readback / Restore 整合](docs/CG-P08-007-native-target-integration.md)：mock-only 整合與持久化 fail-closed 狀態機，沒有 PowerUIAgent 連線或真機寫入。
- [CG-P08-008 Fixture Session OS Advisory Ownership Lock](docs/CG-P08-008-fixture-ownership-lock.md)：以 flock 限制 cooperating fixture sessions；不代表 production XPC lock。
- [CG-P08-009 Fixture Durable Replay Ledger](docs/CG-P08-009-durable-replay-ledger.md)：R07 owner-level fault latch 與受控故障測試 CI #96 通過，非 production replay defense。
- [CG-P08-010 Production Authenticated Session & Replay Protocol](docs/CG-P08-010-production-authenticated-session.md)：三項設計 CI #94/#95/#97 通過；非 production security verification。
- [CG-P08-011 Offline Session Protocol Prototype](docs/CG-P08-011-offline-session-prototype.md)：R01～R07 離線原型驗收通過（最後 CI #104）；R08 結案審查見 [CG-P08-011-review](docs/CG-P08-011-review.md)。此成果不代表 production XPC 或實機控制可用。


- [CG-P08-011 Integration Security Review](docs/CG-P08-011-review.md)：離線候選原型結案、已驗證範圍、production blockers 與下一階段決策清單。
- [CG-P08-012-R01 Production XPC Prerequisites](docs/CG-P08-012-R01-production-xpc-prerequisites.md)：Apple 官方 XPC code-signing enforcement、SMAppService、LaunchAgent/LaunchDaemon、最小權限與未決架構決策；純研究文件，未啟用服務。
- [CG-P08-012-R02 Service Model / Privilege Decision Matrix](docs/CG-P08-012-R02-service-model-privilege-decision-matrix.md)：比較無 Helper、LaunchAgent、LaunchDaemon 與 XPC Service；定義 BAT-102 多使用者限制、全機單一寫入者及條件式部署建議；純研究文件，未建立或註冊服務。
- [CG-P08-012-R03 BAT-102 Multi-user Ownership & Session State Specification](docs/CG-P08-012-R03-bat102-multi-user-session-contract.md)：定義 machine-wide target、session binding、FUS/logout/sleep-wake/restart、single-writer 與 35 個 mock-only acceptance cases；純規格文件，尚未實作 production transport 或實體控制。
- [CG-P08-013-R01 BAT-102 Mock Multi-user Session Tests](docs/CG-P08-013-R01-bat102-fixture-tests.md)：新增 deterministic same-process fixture，驗證 machine-wide target、per-user preference、FUS、dispatch 中斷、sleep/wake 與 logout；CI #109 通過。

- [CG-P08-013-R02 BAT-102 Session Generation & Recovery Matrix](docs/CG-P08-013-R02-bat102-generation-recovery.md)：驗證預設拒絕授權、peer/console evidence、session generation、authorization epoch 與 durable restart recovery；保持 production transport 與硬體控制 disabled。

- [CG-P08-013-R03 BAT-102 CI #110 Fixture Diagnostics Correction](docs/CG-P08-013-R03-ci110-fixture-diagnostics-correction.md)：修正測試 Fixture 誤用 OfflineWriterDiagnostics 欄位的編譯錯誤，不修改正式診斷 API。

- [CG-P08-013-R04 BAT-102 SIGKILL Recovery Assertion Correction](docs/CG-P08-013-R04-ci111-sigkill-checkpoint-correction.md)：同步 SIGKILL 測試對 prepared 恢復後 Journal checkpoint 的預期，保留 dispatched/acknowledged 的位元組不變驗證。

- [CG-P08-013-R05 BAT-102 Remaining Ownership & External Change Tests](docs/CG-P08-013-R05-bat102-remaining-ownership.md)：驗證 background session stale request 不會撤銷新 console user、精確 per-session close、跨使用者 nonce/request replay 防護與 external native change reviewRequired。
