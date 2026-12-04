# CG-P02-002 — 充電上下限與遲滯（純模擬）
前置 CI #6 (47323786640) success，修正 CG-P02-001 測試 Optional 型別問題。
## 規則
PolicyEngine.preflight 保留原 P02-001 gate；evaluate(input,memory) 先 gate 後 threshold。只有 fresh、present、有效 SOC/充電狀態、外部供電且 source=mock、控制設定 enabled、非 sleeping 才進入。真實資料無 intent，全部 executionAuthorized=false，沒有 executor、硬體寫入或 daemon。
SOC <= lower：chargingAllowed / allowCharging；SOC >= upper：holding / inhibitCharging；兩者間：同設定的有效 latch 優先，否則依 observed isCharging 初始化。邊界含等號，SOC 保留小數，不四捨五入；不新增隱藏遲滯百分比。設定範圍與預設沿用 P02-001。尚未實作 active discharge，aboveLimitMode=discharge 時仍 hold；熱保護/低電量安全/睡眠策略/復原將在後續完成。
## Memory contract
PolicyMemory 是 caller-owned in-process desired-state latch；evaluate 純函式，caller 將 nextMemory 傳給下一輪。非實體狀態、非寫入確認，不可用來授權控制。不同 settings（包含非 threshold 設定）失效重新初始化；disabled/blocked/unplugged/real-source 等 gate 返回空 memory；重啟不得載入舊 latch（沒有 Decodable）。同樣設定但事件未送入 engine 的中斷無法自動判斷，未來 integration 必須保證送達與 reset。記憶不跨 session 使用。
## 驗證
既有 preflight 6 tests 改呼叫 preflight；新增 10 tests（含 0/100、精確邊界、小數、完整循環、設定變更、異常清除、全部合法上下限對、真實來源 0–100、決策 JSON）。所有新 intent 僅代表模擬期望值，不會去重寫入，真正 executor 冪等/確認另屬 P03/P04。
對應 BAT-002/003/005/006/008/010/012 的部分純策略行為，未完成硬體控制、通知或 UI 驗收。無 CLI 控制指令。P02-003 接續 maintain / discharge 模擬並區分外部電源實際接入與電池供電來源。
