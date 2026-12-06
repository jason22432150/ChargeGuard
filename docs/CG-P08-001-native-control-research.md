# CG-P08-001 — 原生硬體控制技術研究
研究日期：2026-12-06。前置 CI #72 (47533453176) success。此文件是公開文件、第三方原始碼快照及維護者實機回報的研究；ChargeGuard 尚未在任何真機執行原生控制或獨立驗證其結果。

## 1. 決策摘要
1. Apple 公開的 IOPowerSources 是電池/電源唯讀觀測及變更通知介面，不是充電控制 API。
2. Apple 在 macOS Tahoe 26.4+ 為 Apple Silicon MacBook 提供使用者可操作的 Charge Limit UI，範圍 80–100%。官方文件描述其電池管理行為，未提供第三方 app 可呼叫的公開 setter。
3. macOS 27 的第三方研究發現可透過 PowerUIAgent 私有設定路徑套用 10–99% native target；batt PR #166 已合併，維護者在 M2 Pro / macOS 27.2 / firmware 20457.41.3 回報驗證。但此路徑依賴未公開的 PowerUIAgent preference schema/通知，並非 Apple 支援的公開 API；不是 ChargeGuard 已驗證的支援承諾。
4. macOS 27 Beta 4+ 的部分新 firmware 對直接 SMC 充電控制及 AppleSmartBattery 寫入施加 entitlement gate；root 不足以繞過。macOS 版本不是可靠判斷條件，firmware build 必須納入相容性證據。
5. 對目前 Apple Silicon 新 firmware，優先研究「PowerUIAgent native target」而非直接 SMC charge-inhibit。若其不可用，安全 fallback 是只讀/由使用者使用系統設定；不自動退回 adapter cut 或未知 SMC 寫入。
6. CHIE/adapter cut 會切斷牆上供電而令 Mac 使用電池，並非停止充電後仍由 AC 供電。這不是 native limit 的等價替代；可能導致電池持續放電，必須另有睡眠、crash、低電量及復原保護，因此不列入第一版控制路線。
7. Intel T2 / 非 T2 沒有在本次研究中找到可承諾跨機型、跨 firmware 的公開控制介面；繼續唯讀，個別機型另行研究。

## 2. Apple 公開介面

### IOPowerSources
Apple 文件提供 IOPSCopyPowerSourcesInfo、IOPSCopyPowerSourcesList、IOPSGetPowerSourceDescription、IOPSCopyExternalPowerAdapterDetails 及 IOPowerSources notification callback。用途是取得目前 power source 狀態及監聽變化；字典欄位依電源裝置而異，欄位缺失應保留 unknown，不能補零。ChargeGuard 現有 SystemBatteryReader 使用此唯讀路徑，方向正確。
- API collection: https://developer.apple.com/documentation/iokit/iopowersources_h
- Description: https://developer.apple.com/documentation/iokit/1523867-iopsgetpowersourcedescription
- Notification: https://developer.apple.com/documentation/iokit/1523868-iopsnotificationcreaterunloopsou

### macOS 26.4+ 原生 Charge Limit
Apple 官方文件確認只適用 macOS Tahoe 26.4+ 且具 Apple silicon 的 Mac；使用者在 System Settings > Battery > Charging 設定 80–100%。電量降至設定值以下超過約 5% 時會恢復充電；系統仍可能偶爾充到 100% 以維持電量估算準確。這是 Apple 的系統功能，不代表 Apple 提供第三方程式化設定 API，也不保證精確固定在單一百分比。
- https://support.apple.com/en-us/102338
- 本文件將此列為「使用者可操作的原生功能」，不列為「公開程式化控制介面」。

## 3. macOS 27 私有 native target 研究

### batt（GPL-2.0，僅作研究）
固定原始碼快照：https://github.com/charlie0129/batt/tree/3122539eda08f33fcfa343203df69241406c9df1
重點路徑：`pkg/powerui/powerui.m`、`pkg/powerui/powerui.go`、`pkg/daemon/nativeband.go`、`pkg/smc/charging.go`。
- PR #166（2026-11-04 merged）：https://github.com/charlie0129/batt/pull/166
- PR 描述 10–99% exact native target、非同步套用及 readback/registration verification；維護者在 M2 Pro / macOS 27.2 / firmware 20457.41.3 測試回報目標可註冊。
- 實作研究顯示：macOS 27 native 路徑寫入 root PowerUIAgent 偏好設定並通知服務重新載入；與直接 SMC write 不同。這仍是 private preference schema + private service behavior，不是公開 SDK contract。
- 實際電池反應可能需要約一分鐘；目標已註冊不等於電池即時達標。高於 native target 時，維護者實測報告可能由電池供電並逐步降至目標；這與「高於上限仍保持 AC 供電」是不同語義。
- Apple 的 full-charge mitigation/override 仍可能暫時覆蓋上限。不得將 target registered 顯示成 charging state verified。
- PR #166 討論亦揭露 100% 目標可能代表 limit disabled、持續 hold 的狀態機邊界、睡眠/喚醒及 restart 的恢復風險；no-drain 實驗曾因重啟 powerd 遺失其他程式的 power assertions 而被撤回。ChargeGuard 禁止用重啟 powerd 的方式套用策略。
- README 的 macOS 27 10–99% 說明與 PR 的後續行為調整應一起閱讀；不能只引用 README 功能列表而忽略已知限制。
- 授權 GPL-2.0；ChargeGuard 不複製、移植或連結 batt 程式碼。若未來需要借鑑實作，先做獨立設計與授權審查。

### macOS 27 direct SMC gate
batt issue #152: https://github.com/charlie0129/batt/issues/152
- 研究者在 macOS 27 beta 8 / firmware 20457.1.29 回報 direct charging SMC keys 對 root 也出現 not privileged；部分 key 變成 zero-size placeholder。
- AppleSmartBattery 寫入控制通道亦被拒絕；讀取仍可用。
- 同一 firmware 家族也可能隨 macOS 15.8 / 26.7 安全更新出現，因此「OS major/version」不能作為唯一 backend selector。
- 後續 M2 Pro / macOS 27.2 / firmware 20457.41.3 的 PR #166 回報是 PowerUIAgent native target 可用，不代表 direct SMC charge-inhibit 恢復可用。
- 這些是第三方 issue/PR 實測報告，非 Apple 官方說明，亦非 ChargeGuard 自己的實機證據。

## 4. 其他第三方方案比較

| 專案 | 授權 | 公開描述的路線 | 對 ChargeGuard 的結論 |
|---|---|---|---|
| batt | GPL-2.0 | 舊 firmware 的 SMC/firmware path；macOS 27 native PowerUIAgent path；runtime capability checks | 研究 capability detection、native target/readback；不複製程式碼 |
| chargectl | Apache-2.0 | root helper + XPC；PowerUISmartChargeClient/private prefs；SMC adapter switch；保存/還原使用者設定 | 可參考 typed IPC、state ownership、restore/security 文件；私有 API 和 adapter switch 需獨立驗證 |
| bclm | MIT | BCLM/SMC 寫入；README 明確警告 macOS 15+ kernel entitlement enforcement | 不用舊 BCLM 路線，不為它關閉 SIP |

固定快照：
- chargectl: https://github.com/tyldra/chargectl/tree/f003e6066d7855322d3c88f7aff35ae9479eafbf
  - `Daemon/MacOSChargeLimit.swift`、`Daemon/ChargeController.swift`、`Shared/SMC/SMC.swift`、`SECURITY.md`
  - README/SECURITY 說明 root helper 可修改電源狀態及 PowerUI 設定，且 XPC peer authentication、root-owned helper、設定 restore 是安全邊界。即使 Apache-2.0 允許依授權條款使用程式碼，ChargeGuard 目前沒有 LICENSE 檔，本任務不複製。
- bclm: https://github.com/zackelia/bclm/tree/ae2c209614755d81bf5b788513dba1d44280a6f6
  - README 警告 macOS 15+ 不工作，除非停用 SIP；ChargeGuard 明確不採用停用 SIP 的方式。
- ChargeGuard repository 目前未發現 LICENSE 檔；在決定發行與引用任何第三方程式碼前，先確定 ChargeGuard 自身授權及 NOTICE/attribution 策略。

## 5. ChargeGuard 建議架構

### Backend 分層
1. `PublicPowerSourceReader`: IOPowerSources，公開唯讀，保留缺失值與來源時間。
2. `AppleNativeChargeLimitBackend`: 候選為 macOS 27 PowerUIAgent native target；private interface adapter 必須獨立模組、可停用、嚴格版本/firmware/runtime probe。不能宣稱 Apple 官方支援。只有當讀回、registration、restore 語義均有獨立證據時才考慮實作。
3. `LegacySMCBackend`: 暫不開放。舊 firmware 個別機型研究；在新 firmware 上 direct charge-control key gate 必須 fail closed。
4. `AdapterPowerSwitchBackend`: 暫不列入第一版。它改變牆上供電並使電池放電，睡眠/崩潰/低電量情況與 native charge limit 不同；不可作無條件 fallback。
5. `IntelBackend`: 只讀，待 T2/non-T2 各自建立實機與 firmware 證據。
6. `MockBackend`: 保留 CI 模擬，不可提升為實機能力。

### 能力必須拆分
`setNativeUpperLimit`、`readNativeLimit`、`verifyNativeRegistration`、`restoreOriginalNativeLimit`、`inhibitCharging`、`allowCharging`、`switchAdapterSupply`、`forceDischarge`、`sleepSafeRestore`、`magSafeLED` 不是同一能力。每項都要有獨立 capability evidence 和 restore semantics。Native upper target 不代表 direct charge inhibit、force discharge 或 adapter switching。
- 任何寫入前先讀取並保存原始使用者設定；保存失敗即拒絕寫入。
- 使用者在 System Settings 變更設定時，ChargeGuard 不可默默覆蓋；偵測外部修改後停止寫入並要求重新確認。
- XPC 僅允許固定 typed operations；UI 不得直接執行 SMC/PowerUI 寫入。Helper 最小權限、固定 peer identity、單一寫入者、持久化 intent、啟動/睡眠/喚醒/崩潰/卸載復原都必須完成 review。
- 每次寫入後需確認設定 readback、服務 registration 及獨立電池狀態；只收到 API success/ACK 不足以宣告完成。
- 禁止停用 SIP、FileVault、Gatekeeper；禁止偽造 Apple private entitlement、注入 powerd、重啟 powerd、全 SMC key dump、未知 key write 或為驗證刻意深度放電/加熱。

## 6. 對既有 ChargeGuard 程式碼的影響
- `AppleSiliconCapabilities.assess` 目前依 OS 版本將 26.4+ 列為 `nativeLimitResearch` candidate。這只是研究候選，不可當成 firmware capability 或執行授權。
- `IntelModelCatalog` 目前是有限型號推測，不是實體 T2 chip attestation。
- `SMCServiceDiscovery` 僅發現 registry service，不代表可讀取控制 key，更不代表可寫入。
- `AppleSiliconBackend.execute` 與 `IntelBackend.execute` 仍必須維持 `controlUnavailable`；本研究不改變此行為。
- P08-002 應新增 firmware/build evidence 與 capability report；OS version/model 僅作 metadata，不可直接選擇可寫 backend。
- P08-003 先完成原始設定保存、衝突偵測、復原狀態機，再設計任何寫入路徑。

## 7. 實機研究優先順序與驗收條件
第一候選：使用者的 Apple Silicon M2 Max MacBook（已知 macOS 27.2.1，但此文件尚無本機實際 firmware/build 證據）。此機型只能作待驗證候選，不能直接沿用 M2 Pro 測試結果。需要收集精確 model identifier、OS product/build、hardware architecture、firmware version、battery presence、native limit UI 可見狀態；不收集序號、UUID、帳號或網路資訊。
第二候選：Intel T2 MacBook；第三候選：Intel non-T2 MacBook。需逐機收集 firmware，不能依年份或型號列表推定實際 chip。
實機驗收先做唯讀；使用者明確同意前不得改變原生設定。任何未來寫入測試都必須逐項授權、保存原始狀態、單一 bounded operation、獨立 readback、確認 restore，且不得與其他 charge limiter 同時運作。測試失敗時保留 evidence 並停止，不自動重試。

## 8. P08 後續順序
| 任務 | 交付 |
|---|---|
| P08-001 | 本研究文件、公開/私有 API 判斷、第三方實作及授權比較（本次） |
| P08-002 | 只讀 firmware/model/OS/build/native-limit evidence collector，修正相容性資料不足 |
| P08-003 | 原始設定 snapshot、外部變更偵測、可驗證 restore state machine |
| P08-004 | XPC peer authentication、單一寫入者及 helper threat model |
| P08-005 | Apple Silicon PowerUIAgent native target adapter 設計/隔離 prototype（先 mock，不寫真機） |
| P08-006 | native target readback/registration/restore 測試及失敗鎖定 |
| P08-007 | 單一能力的明確授權實機驗收 |
| P08-008 | sleep/wake、21-day override、低電量及異常復原驗收 |
| P08-009 | Intel T2/non-T2 個別研究與平台矩陣 |
| P08-010 | 原生控制最終驗收與 Release Gate 審查 |

P08-001 不新增任何原生寫入程式碼、不執行 SMC/PowerUI 操作、不安裝 Helper、不要求 sudo、不更改 SIP/FileVault、不執行實機充放電。現有全部 physical-control blockers 與 release blockers 保持未滿足。
