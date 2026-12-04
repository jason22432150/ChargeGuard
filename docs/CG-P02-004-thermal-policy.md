# CG-P02-004 — 熱保護（純模擬）
前置 CI #8 (47325965838) success。
- ThermalSettings 預設 disabled、40°C maximum、3°C hysteresis、120 秒 cooldown；範圍 30–50°C / 2–10°C / 30–600 秒。舊 PolicySettings JSON 缺 thermal 時遷移至 disabled；存在但無效（含 null）拒絕。所有參數為設計提案、非 Apple 或原廠安全門檻。
- 明確 ThermalSample(celsius, acquiredAt) + monotonicNow；僅接受 mock、fresh、present、awake、finite 0–90°C、非未來且 <=60 秒。從未採用 diagnostic-unverified BatteryDetails temperature。真實/unsupported snapshot 不產生意圖，所有 executionAuthorized=false。
- >= max 立即 overheated；hold 中須 <= max-hysteresis 連續觀察滿 cooldown；依樣本取得時間而非呼叫時間，最大間隔 60 秒，重複樣本不累計，逆序/同時間異值/失效/睡眠清除 dwell。缺資料採 unavailable hold，恢復後亦需 cooldown。熱設定改變保留 hold 但重設 dwell；總開關或熱保護關閉清除 thermal memory。連續觀察不等於實際連續溫度。
- ThermalAssessment status/warning/inhibitRequired 分離，警示分類 chargingOverheat/dischargingOverheat/overheat/temperatureUnavailable，未實作通知、提醒抑制或次日恢復。拔電仍可產生模擬警示，無控制意圖。thermalHold 覆蓋正常充電與主動放電（即使 SOC <= lower）。熱保護保持前次合法 charge latch；未擁有放電不接管。自家模擬放電遇熱或資料失效先發 restoreAdapter，並保持 thermal.inhibitRequired=true；恢復觀察後 inhibitCharging。restoreAdapter 與熱限制為不可拆分的未來執行合約，無真實執行器或原子硬體保證；P02-005/P03/P04 須定義完整衝突、逾時、確認及恢復。現有模擬策略不允許任何真機寫入。
- BAT-031–037 部分模擬策略；BAT-038–040 通知實作待後續（警示與 inhibit 已分離）。新增 11 XCTest 方法。實體 Intel/Apple Silicon 溫度編碼、採樣/失效及效能尚未驗證。
