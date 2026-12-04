# CG-P01-002 — 進階唯讀監測
前置 CI #1 (47318680025) 已通過。此階段全部 IORegistry 詳細值標記 diagnostic-unverified，禁止用於安全控制；真實機型、來源及單位未獨立驗證。
來源（外部觀察、非 Apple ABI 承諾）：
- https://tendmac.app/guides/macos-27-battery-data-ioreg （2026-11-10，M2 Max macOS 27.2）
- https://deallocatedobjects.com/posts/reading-mac-battery-health-from-iokit （2026-11-04，M1 Max macOS 27.0.1）
- https://github.com/exelban/stats/issues/3392
- https://github.com/XBTDMT/xbt-battery/blob/main/docs/MACOS-27.md （電流可能過期或符號與狀態矛盾）
獨立實作，不移植來源程式碼。三層資料來源：AppleSmartBattery、其 BatteryData、單一直接 AppleSmartBatteryPack 子節點 BatteryData。多個 battery service 不選取；多個 pack 不使用 pack 資料。僅輸出 allowlist 數值及來源，不輸出序號、完整字典或裝置識別資料。優先欄位名稱，再按上述位置；無效候選跳過。未作機型驗證的合理範圍只作診斷過濾，不是硬體安全門檻。
容量 mAh：明確 raw/design/full/nominal/remaining 欄位；不採用可能是百分比的 CurrentCapacity/MaxCapacity。估算健康度 = raw/full / design，不等於 Apple 最大容量，不截斷 100%，過度異常比率省略。溫度候選按 0.01°C，不猜 Kelvin、不把 0 顯示為正常溫度；Intel 編碼仍須實測。電壓 mV、電流 mA（處理 64-bit signed/wrapped），電池估算 W = mV*mA/1e6；符號矛盾時省略功率，不等於整機耗電。IOPS 和 Registry 各有 sampledAt，非原子快照；真實 freshness、跨睡眠有效性與 stale current 偵測待後續。
BAT-018–025：診斷讀取及 mock 測試路徑已建立，尚未完成實機驗收。Apple 系統健康度、Intel 特有欄位、其他多 pack 拓撲未實作。沒有新增寫入、sudo、helper 或控制策略。
CLI：swift run chargeguard-cli --mock charging 可檢視模擬 JSON；swift run chargeguard-cli 可讀一次本機資料（唯讀）。CI 沿用 macos-15，無電池 runner 不可當實機驗證。
