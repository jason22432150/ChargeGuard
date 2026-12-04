# CG-P02-007 — 統一安全協調器（純模擬）
前置 CI #12 success。SafetyCoordinator.advance 為 SleepPolicy / PolicyEngine / RecoveryController 之唯一模擬仲裁入口（原模組仍可獨立測試）；顯式 simulationAllowed=true、serial caller、session-local memory、無 executor、所有 executionAuthorized=false。真實或不支援來源、無模擬授權、時計故障、復原故障鎖定且無自動重設。真實診斷仍使用 P01，不進此模擬 session。
- 一般意圖檢查：有效模擬提案、enabled、fresh、合適 phase；禁止 thermal inhibit 下 allowCharging / forceDischarge；低電量或非 awake 禁止 forceDischarge。trace 記錄候選與復原原因，非第二操作管道。
- 自家模擬放電 restoreAdapter 交 RecoveryController；pending 優先於所有一般意圖，僅在 dispatch 時輸出 restoreAdapter + attempt。最多 3 次、5 秒確認 timeout、2/4 秒退避。tick 由呼叫者送入，不是背景排程。無真實操作；restoreSystem 未接入協調器，後續 P03/P04 定義權限與復原語義。
- 復原需 matching attempt feedback (deadline 前) 及 ACK 後嚴格較新的當前 generation 有效 connected adapter observation，有 thermal inhibit constraint 時還必須觀察到 isCharging=false；10 秒觀察逾時鎖定。僅觀察供電、同筆 ACK、舊樣本均不可解除。完成當輪不發普通意圖，下一筆再評估。復原中覆蓋下層可能提早清除的 latch。
- 睡眠/喚醒邊界不 dispatch；中斷尚未確認 attempt，保留次數並退避；等 fresh wake sample 再續。準備階段可首次發復原意圖，不保證實際 OS 給足時間。若恢復觀察逾時跨睡眠，重新評估時可進故障；不依賴真實休眠時計行為。
- thermal inhibit sticky during recovery。若 in-flight 或已 ACK 的無熱限制操作遇到更嚴格熱限制，保守 fault，避免接受錯誤確認；尚無原子取消或替換、真正硬體 rollback。故障輸出 thermal constraint 為診斷，非實體保護確認。普通充電/停止/強制放電意圖沒有 ACK 執行生命週期；故障鎖定不保證物理狀態已解除，P03/P04 必須另行建立。無真實 IPC、持久化、權限或硬體測試。
- 新增 12 XCTest 方法：授權隔離、observed vs ACK、post-ACK 新樣本、timeout、有限 retry、sleep/wake feedback、thermal 衝突、clock、trace、熱限制 readback 及休眠 idle tick。P02-008 補完整情境、CLI 模擬及需求驗收。
