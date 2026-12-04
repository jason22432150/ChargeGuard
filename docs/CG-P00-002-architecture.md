# CG-P00-002 — 技術可行性與安全架構
日期：2026-12-04
狀態：設計基準（待實機驗證）；不代表控制功能已實作。
關聯：BAT-001–108、CG-P00-001。

## 1. 技術選型
暫定 Swift 5.9 相容語法、SwiftPM 核心、XCTest、SwiftUI + AppKit 原生 UI。最低部署目標暫定 macOS 13（SMAppService），優先驗證 macOS 15/26/27；Intel 與 ARM64 皆為目標而非已認證支援。舊版 10.15–12 保留研究，不阻塞 MVP。未確定授權、Team ID、Developer ID 或發行模式；不擅自指定。核心不依賴第三方套件，歷史資料庫與帳號延後。P01 可先用 SwiftPM，不要求建立已簽名 App bundle。

## 2. 參考證據與邊界
- Apple IOPowerSources：https://developer.apple.com/documentation/iokit/iopowersources_h
- IOPS snapshot：https://developer.apple.com/documentation/iokit/1523839-iopscopypowersourcesinfo
- IOPS events：https://developer.apple.com/documentation/iokit/1523868-iopsnotificationcreaterunloopsou
- CurrentCapacity 比例：https://developer.apple.com/documentation/iokit/kiopscurrentcapacitykey
- SMAppService：https://developer.apple.com/documentation/servicemanagement/smappservice
- Code signing requirements：https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements
- Sleep/wake UI events：https://developer.apple.com/documentation/appkit/nsworkspace
- Apple 原生充電上限：https://support.apple.com/zh-tw/102338 （2026-04-09：macOS 26.4+ Apple Silicon，80–100%，可能偶爾充至 100%，下降超過 5% 再充）
- 社群實作研究入口：https://github.com/zackelia/bclm ; https://github.com/killerk3emstar/OpenDente ; https://github.com/tyldra/chargectl 。這些是未獨立實測的參考，不視為 Apple 公開控制 API，也不表示其支援矩陣適用 ChargeGuard。引用行為設計，未審核授權前不移植程式碼。
- 原生上限有使用者介面不等於公開程式化設定 API；尚無已驗證的公開寫入 API。不同 OS、SMC 與機型可能有不同控制路徑，未知組合預設唯讀。不自動關閉 Apple 最佳化充電，不自動修改原生上限，不覆寫其他工具的控制。

## 3. 分層與依賴
- ChargeGuardCore：純 Swift 資料型別、有效性判斷、策略、決策原因；不得依賴 IOKit、UI 或 root。
- ChargeGuardMonitoring：IOPowerSources 讀取與事件；IORegistry 擴充欄位獨立 adapter。
- ChargeGuardCLI：P01 唯讀 diagnostics；不得安裝服務或寫入。
- ChargeGuardApp：使用者 UI、設定、通知、啟用/停用與錯誤呈現；不得直接寫入 SMC。
- ChargeGuardHelper：將來的唯一寫入擁有者及策略執行者；serial actor/queue；執行前重新取得可靠的本機狀態；不信任 UI 回傳的感測值；使用最小權限，必要時才是 privileged daemon。
- ChargeGuardHardware：依 OS/機型/硬體能力選擇實作；唯讀、模擬及真實 adapter 分隔，真實 adapter 預設禁止。核心策略只有意圖，不產生任意 key/value 寫入。
- ChargeGuardIPC：版本化、型別化命令；不暴露 shell、任意檔案操作或 raw SMC write。
- UI → IPC → helper policy/executor → hardware adapter；monitor → snapshot → core/UI/helper；所有寫入由一處仲裁。

## 4. Telemetry contract
BatterySnapshot 包含來源、timestamp、單調時鐘 freshness、presence (present/absent/unknown)、SOC (0–100)、電源來源 (AC/battery/unknown)、isCharging (optional)、溫度、容量、健康、循環、電壓/電流/功率、剩餘時間。欄位可為 unavailable/invalid/stale，不將 unknown 填為 0。
- IOPS CurrentCapacity / MaxCapacity 可算 SOC（兩者同單位且 max>0）；不可直接標記 mAh。
- 僅經驗證的 IORegistry 容量欄位可標 mAh；電壓 mV、電流 mA、溫度 °C 需查證每個來源及機型編碼。功率 W = mV × mA / 1e6，符號與實際充放電需核對，不將其當作整機功率。原始資料和推導值應可區分。
- 系統健康狀態文字與容量比健康度是不同指標。剩餘時間 unknown/unlimited/estimated 分開表示，注意各 API 時間單位。
- 不讀取 UPS 作為內建電池。無電池、VM 或桌機是正常唯讀結果，不是 0%。
- 優先事件驅動，另有有限頻率的 reconciliation；避免忙迴圈。啟動、睡眠喚醒、電源變更後刷新；跨睡眠舊樣本不可寫入依據。P01 初始建議 30 秒 reconciliation（可測後調整），不做背景高頻輪詢。

## 5. Policy engine (P02)
狀態：disabled/system-managed、monitor-only、charging-allowed、holding、discharging、thermal-hold、sleep-preparing、fault/restore-pending。
預設：monitor-only、控制關閉、主動放電關閉；示範配置 lower=25 upper=80 僅作模擬。lower<upper 且範圍經 capability 限制；拒絕無效值而非靜默改值。
決策優先序：韌體安全/失效保護 > 明確停用/復原 > 低電量安全（禁止強制放電）與超溫限制（不得命令繼續充電） > 睡眠策略 > 上下限/保持/主動放電。低電量與過熱並存：取消強制放電、交回安全供電/充電仲裁，警告，不覆蓋韌體，具體操作依後端驗證。上下限之間保持上次有效 hold/charge latch（不是每次一低於上限就充電）；設定更新及重啟未知 latch 時按明確安全初始規則，待 P02 測試。熱保護的恢復門檻、冷卻時間、freshness、主動放電低電量安全門檻尚待定，不冒充原廠預設。
明確區分「要求」「硬體寫入成功」「讀回確認」「電池實際狀態」。命令可失敗、超時、重複；同意圖冪等；有限重試與 backoff。沒有確認不顯示已控制。

## 6. Capability 與故障復原
能力項：readBattery, inhibitCharge, allowCharge, restoreSystem, forceDischarge, restoreAdapter, hardwareLimit, thermalHold, sleepHandling, magSafeLED。逐項記錄 unsupported/unknown/verified，綁定機型、OS build、後端版本與驗證證據。單有 CPU 架構或 key 存在不足以啟用。
只允許使用者明確 opt-in 且能力驗證通過的操作；若可靠的 restoreSystem 路徑未證實，禁止真實寫入。控制所有權衝突（系統策略、其他充電管理器、外部變更）時停用自動爭奪、提示並按已驗證路徑釋放本程式自己的控制。禁止探測性寫入未知 SMC key，禁止改動 SIP、FileVault、韌體保護。
錯誤、過期數據、拔電、停用、卸載、版本不相容、sleep/wake 失配需安全收斂；釋放自家強制放電優先。不承諾 process 崩潰、完全關機或深度休眠一定能復原，需實機驗證，無法復原須清楚告警與提供恢復流程。啟動檢查未完成交易/復原標記，不盲目重放舊寫入。禁止以永久阻止睡眠作為預設解法。

## 7. Helper 安全設計（P03）
SMAppService 管理安裝、授權狀態、啟用、卸載；最終方式視簽名、OS 與包裝測試。XPC peer 使用 OS 支援的簽章 requirement 驗證（Team ID + bundle identity 等），不僅以 PID、路徑或 UID 信任；操作授權另行檢查活躍使用者/管理員政策；未簽名開發環境只能使用 mock。限定 request schema、協定版本、大小、速率，拒絕未知動作和不相容版本。daemon 保存必要設定與恢復狀態於受保護路徑；安全檔案權限與原子更新；不得記錄敏感識別資訊或傳送 telemetry。多使用者只有一個控制所有權，非前景帳號不得任意覆寫；管理政策待 P03 定義。卸載先安全解除控制，驗證狀態後再解除註冊，失敗不得謊稱完成。簽名、公證與真實權限流程是發行前驗收，不以 CI 模擬結果代替。

## 8. 分階段驗收
P01：SwiftPM skeleton；Core snapshot/schema；IOPS read-only monitor；mock fixtures（AC/battery/no battery/invalid）；唯讀 CLI；測試；macOS runner CI。Linux 若可編譯純 Core 只能作補充。GitHub hosted Mac 可能無電池，CI 不期待真實 telemetry。先不安裝 daemon、不寫硬體。CI commit title 帶 CG-P01-xxx。
P02：純策略決策表、邊界、遲滯、事件順序、熱/低電/休眠衝突、過期資料及復原測試。
P03：IPC/簽名/權限/生命週期，mock integration 與拒絕測試。
P04：先收集真實 ARM64 / Intel MacBook 唯讀資料，逐機型建立 evidence；明確審核、操作者同意後，單一能力可逆小步驗證；無 restore 路徑禁止寫入。記錄 OS build、型號（不記序號）、前後狀態、恢復及失敗；不使用 VM 充電結果作硬體驗證。實機驗收含拔插電、閒置、合蓋、喚醒、重開、停用、崩潰、第三方衝突。
P05–07：熱保護、通知、睡眠、LED、UI/在地化、效能、簽名/封裝/卸載。逐項對 BAT-001–108 做 evidence mapping，未實作不得標完成。
本次僅完成設計基準；原廠 Battery 二進位及實機均未分析。無程式、CI 或硬體控制驗證。未確定的版本、預設值、簽名及授權需後續核實。
