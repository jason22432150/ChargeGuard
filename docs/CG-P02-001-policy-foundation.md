# CG-P02-001 — 純策略引擎基礎
前置：P01 軟體基礎 CI #4 (47322887355) success。實機、雙架構、Apple 最大容量、效能、BAT-030 unlimited 等未完成，獨立追蹤。
## 設定
ChargeLimits: lower 10–90、upper 15–100、lower < upper（候選產品範圍非硬體能力）；不自動修正非法值。直接建構與 Codable 解碼均驗證。預設 disabled、25/80、aboveLimit maintain、sleep maintain。以上是 ChargeGuard 暫定模擬設定，非原廠值、非硬體安全認證。AboveLimitMode 與 SleepChargingMode 先定義型別，尚無實際決策效果；thermal settings 延至 P02-004。
## 前置狀態機
純 evaluate(input) -> decision，無讀取、時間、IOKit、IPC、root 或副作用。輸入：設定、freshness、snapshot、sleeping。優先序：disabled -> sleep -> missing/unavailable -> stale -> unsupported -> presence -> SOC -> power source -> charging state -> unplugged/inconsistent -> real source monitor-only -> mock ready。
P02-001 只定義 gate，不執行充放電演算法。所有輸出 intent=none / executionAuthorized=false；readyForEvaluation 只代表可進入後續模擬演算法，不代表已控制或允許寫入。真實 snapshot 永遠不進入 active 模擬。未知資料不填 0；拔電不請求充電/放電；不使用未驗證 registry 數值。
P02-002 後續引入 latch、邊界、重新啟動與設定變更規則；P02-003 maintain/discharge；P02-004 thermal；P02-005 故障復原；P02-006 sleep/wake；P02-007 交互衝突；P02-008 驗收。真實 restore 路徑與硬體授權另屬 P03/P04，不能透過設定 enabled 啟用。
## 測試
4 個設定測試與 6 個前置策略測試，包含範圍窮舉、非法 JSON、default disabled、sleep/stale/unknown/absent、拔電、真實唯讀、模擬、決策 JSON 與 deterministic 結果。沿用既有 macos-15 CI。無 CLI 控制功能新增。
