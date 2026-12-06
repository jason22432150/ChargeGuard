# CG-P08-005 — 電池控制器衝突偵測與能力隔離
日期：2026-12-06。前置 CG-P08-004 commit 338ee0cf0d22f9e0a5a24b95180de7a55315fc82；CI #78 (47597671535) success。

## 1. 任務目標
建立唯讀 controller inventory、電源狀態矛盾檢查及獨立 capability evidence。此任務先確認 ChargeGuard 不會把「電池正在使用 AC」、「電池停止充電」或「OS 版本符合功能門檻」錯誤解讀成某個控制器已啟用，更不會將一種能力推論成另一種能力。

新增 CLI：
`swift run chargeguard-cli --controller-diagnose`

本任務不安裝 Helper、不掃描第三方 App/程序、不讀取私有 PowerUIAgent preferences、不操作 SMC/IOKit writer、不更改系統設定，也不授權任何控制。

## 2. 已確認的 Apple 功能差異
### Apple 原生 Charge Limit
Apple 官方文件明確要求 macOS Tahoe 26.4 或更新版本及 Apple silicon Mac；使用者可在 System Settings > Battery > Charging 設定 80% 至 100%。電池低於上限超過約 5% 時會恢復充電；即使使用 Charge Limit，macOS 仍可能偶爾充至 100% 以維持電量估算準確。
- 官方來源：https://support.apple.com/en-us/102338
- 本專案只判斷 OS/架構門檻是否符合；HostIdentity 的型號字串尚未映射完整產品家族，因此這不是完整機型資格認證。
- Apple 文件描述 UI 功能，沒有提供可供本專案使用的公開 setter/readback API 契約；本任務不讀取私有 preference。執行狀態固定 notInspectable，active=nil。

### Optimized Battery Charging
Apple 官方文件要求 macOS Big Sur 11 或更新版本。此功能會學習日常使用模式，並可能延遲 80% 以上的充電；使用者可在 Battery 設定中開關。這和固定 Charge Limit 是不同的控制來源。
- 同一官方來源：https://support.apple.com/en-us/102338
- 本任務只評估 OS 版本門檻；不推測使用者是否開啟或目前是否處於 Charging On Hold。

### Battery Health Management
Apple 另有 Intel-based Mac laptops 的 Battery Health Management 文件，說明系統依電池溫度歷史及充電模式，可能暫時降低最大充電量。
- 官方來源：https://support.apple.com/en-ca/102588
- 本任務只把 Intel + macOS 10.15.5+ 標記為文件涵蓋範圍候選；Apple Silicon 回報 unknown，不將 Intel 文件範圍推論成 Apple Silicon 的功能缺失。
- 目前沒有讀取 Battery Health Management 開關/即時狀態的公開 API 證據，故 active=nil。

### 第三方充電控制器
AlDente、BatFi、batt 等工具可能使用不同的原生、Helper、私有設定或 SMC 路徑。單純列出目前執行程序不能證明它真的控制充電；背景 daemon、CLI、排程工作也可能漏掉。為避免掃描並輸出使用者安裝的 App/程序清單，本任務不做 process/launchd inventory，第三方控制器狀態為 notInspected、active=nil。未來若要做，需明確定義 allowlist、資料最小化及誤判處理，不能只靠程序名稱授權。

### IOPowerSources / adapter power state
Apple 的 IOPowerSources API 提供目前電池與電源來源狀態、外部電源資訊及變更通知；它是 power-source observation，不是原生 Charge Limit、Optimized Battery Charging 或第三方控制器設定讀取介面。
- Apple Developer：https://developer.apple.com/documentation/iokit/iopowersources_h
- 本任務沿用現有 SystemBatteryReader / BatterySnapshot 的唯讀快照，不新增 Registry 全量列舉或 raw SMC key dump。

## 3. 證據與衝突分類
Controller inventory 包含四個彼此獨立來源：
1. appleNativeChargeLimit：notInspectable；OS/Apple Silicon gate 可符合，但 active 不可推定。
2. optimizedBatteryCharging：notInspectable；只檢查 macOS 11+ 文件門檻。
3. batteryHealthManagement：notInspectable；只檢查 Intel + macOS 10.15.5+ 文件範圍。
4. thirdPartyController：notInspected；不掃描程序、launchd 或已安裝 App。

PowerSourceObservation：
- externalPowerCharging：AC power source 且 IOPS 表示正在充電。
- externalPowerNotChargingBelowFull：AC power source、未充電且 SOC < 100%。可能是原生上限、Optimized Battery Charging、Battery Health Management、熱保護、adapter 能力或其他原因；不得歸因給任何單一 controller，也不視為衝突。
- externalPowerNotChargingAtFull：AC power source、未充電且 SOC = 100%。
- batteryDischarging：使用電池且 IOPS 表示未充電。
- batteryDischargingWithAdapterConnected：adapterConnection 與 powerSource 同時回報接上 adapter、但目前使用電池；可能是供電不足或系統負載，單憑此資料不判為衝突。
- contradictory：IOPS 同時回報「使用電池卻正在充電」，或回報 adapter 已斷線卻又以 adapter 為目前 power source。
- unknown / unavailable / noBattery / simulated：資料不足、平台不支援、無內建電池或 mock 資料。

只有明確矛盾才列 conflict finding 並標示 blocksControl=true。單純停充、SOC 低於 100%、adapter 接上但電池仍放電，都不能直接當作控制器衝突。

## 4. Capability isolation
每個能力都獨立輸出狀態，不能因為 readBattery=observed 就推導 native limit 可讀/可寫：
- readBattery / readPowerSource：依 IOPowerSources snapshot 標記 observed、simulated、unknown 或 unsupported。
- inspectNativeChargeLimit / inspectOptimizedBatteryCharging / inspectBatteryHealthManagement：notInspectable。
- inspectThirdPartyController：notInspected。
- setNativeChargeLimit / inhibitCharging / forceDischarge / switchAdapterSupply / restoreOriginalSettings：notImplemented。
所有 capability 的 controlAuthorized 固定 false；報告 physicalMachineVerified、executionAuthorized 也固定 false。

## 5. CLI / 測試 / CI
- `--controller-diagnose` 僅接受單一參數；多餘參數立即拒絕。
- 新增 ControllerConflictDiagnosticsTests：涵蓋 Charge Limit 26.4 邊界、Optimized Battery Charging 11.0 邊界、Intel Battery Health Management 10.15.5 範圍、Apple Silicon unknown、第三方不掃描、外部供電停充不誤判、兩種 telemetry 矛盾、adapter connected 但電池放電、unknown/missing、mock 隔離、host identity 變更、capability 獨立及 JSON 隱私。
- CI 使用 macOS runner 執行一次真實唯讀 CLI smoke；不要求 runner 有內建電池或特定架構，不上傳原始資料。
- 沒有實機控制測試、沒有 GUI 狀態擷取、沒有第三方程序盤點。

## 6. 已知限制
- Apple 官方文件說明使用者可在 System Settings 操作功能，但未提供本專案可使用的公開狀態讀取 API 契約；notInspectable 不等於功能未啟用。
- 第三方控制器可能存在但本版不掃描；notInspected 不等於不存在。
- SystemBatteryReader 的 adapterConnection 目前可能為 unknown；unknown 不得補成 disconnected。
- PowerSource telemetry 是瞬時觀測，不等於長時間充電策略或韌體 target。
- Native Charge Limit 的 platform gate 僅檢查 OS/architecture；沒有完整產品家族、firmware、服務 registration、實機 readback 或設定值。
- 所有寫入、控制及復原能力仍未實作；P08-004 的 production XPC security 模型尚未落地。

## 7. 下一步 CG-P08-006
在衝突分類與 capability isolation 已建立後，設計 PowerUIAgent native target adapter 的獨立邊界及 mock-only protocol。先定義 target registration/readback/restore 三個分離能力、錯誤分類、版本/firmware gate、原始值 ownership 和 service restart 行為。只允許 fixture/mock 驗證，不連接 PowerUIAgent、不寫入真機、不安裝 Helper。實機 adapter 只有在後續 XPC、single-writer、restore 及明確授權 gate 全部完成後才能研究啟用。
