# CG-P01-001 — SwiftPM 唯讀骨架
狀態：程式已提交後以 CI 結果為準；尚無實機驗證。
- Swift tools 5.9、macOS deployment 13、無外部 Swift 套件。
- Core snapshot、IOPowerSources 讀取、mock scenario、JSON CLI、XCTest。
- IOPS API： https://developer.apple.com/documentation/iokit/iopowersources_h
- 僅 internal battery；UPS 不視為內建電池。未知值省略 JSON 欄位、不填 0。SOC 由同單位比例取得，不聲稱是 mAh。
- 可執行 swift build（編譯）；swift test（驗證）；swift run chargeguard-cli（讀取一次，不改設定）；swift run chargeguard-cli --mock charging（模擬，不操作硬體）。不需要 sudo。
- CI macos-15，無高權限服務安裝或硬體寫入。hosted runner 無電池可視為正常；非 macOS fallback 為 unsupported。
- BAT-016、026–029 僅建立部分資料路徑，尚未完成 UI 或實機驗收。
- 後續：IORegistry 進階欄位、單位/來源驗證、事件訂閱及單調 freshness、完整診斷/錯誤分類、雙架構測試。暫不提供容量 mAh、溫度、循環、健康、功率，以免誤判。所有充放電寫入仍未實作。
