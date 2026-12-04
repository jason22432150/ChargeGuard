# CG-P01-003 — 即時唯讀監測
前置 CI #2 success (47319738221)。本階段只做唯讀，不安裝 daemon 或寫入 SMC。
- BatteryMonitor main-thread/run-loop confined；IOPSNotificationCreateRunLoopSource (macOS)、NSWorkspace willSleep/didWake 訂閱；mock 不訂閱系統事件。明確 start/stop，stop 可重複，持有者須先 stop 再釋放；callback 未保留 self，避免循環引用。尚未驗證 CLI 在所有登入/睡眠環境均收到 workspace 通知；IOPS source 建立失敗仍依 periodic reconciliation，不宣稱事件訂閱成功。
- 事件固定 250 ms 合併窗（非 trailing debounce，不因事件連續而無限延期）；每 30 秒補償，timer tolerance 最多 1 秒。啟動、喚醒立即讀；睡眠清空 pending，輸出 stale、不附快照。非原子讀取不保證感測器新鮮；單調 uptime 從 acquisition start 計，maxAge = interval*2+debounce，freshness on demand/每次 emit 檢查；未取得 sleep 通知不能保證跨 sleep 失效。fresh 只代表採集年齡，不是硬體有效或控制授權；unknown/absent 快照仍可能是新取得的狀態。
- CLI 單次 JSON 保留；--watch 為 NDJSON、--interval 1..300 秒、--count 1..100000（包含 sleep/wake 等更新）；SIGINT/SIGTERM 觸發 teardown。mock watch 可在無電池環境測試，不偽造 hardware events。
- swift run chargeguard-cli --watch：持續讀取 JSON，每行一筆，Ctrl-C 停止。
- swift run chargeguard-cli --mock charging --watch --interval 1 --count 2：模擬兩筆，約一秒後自動停止，無硬體操作。
- Apple API 參考：https://developer.apple.com/documentation/iokit/iopowersources_h ; https://developer.apple.com/documentation/appkit/nsworkspace/willsleepnotification ; https://developer.apple.com/documentation/appkit/nsworkspace/didwakenotification
- 新增 4 個 XCTest 方法、bounded watch smoke；CI 不驗證實體插拔與 sleep/wake。尚未量測 CPU、記憶體、能源，未提供常駐背景服務、sensor-level stale 檢測或控制授權。
