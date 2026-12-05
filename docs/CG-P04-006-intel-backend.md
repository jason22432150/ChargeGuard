# CG-P04-006 — Intel 唯讀後端
前置 CI #32 (47392289832) workflow failure / job cancelled / no steps；根因未確認。本次保留完整 CI，重新驗收 P04-005/006。
## 來源與範圍
- Apple 官方 T2 產品清單 https://support.apple.com/zh-tw/103265 ：Intel MacBook Pro / Air 2018–2020（不含 M1）。
- Apple Model Identifier https://support.apple.com/zh-tw/108052 、https://support.apple.com/zh-tw/102869 ：精確列出 2018–2020 Pro 15,1–15,4 / 16,1–16,4、Air 8,1/8,2/9,1，選定 2016–2017 Pro 13,1/2/3、14,1/2/3 為非 T2 research。非完整舊機型清單。Air 完整頁部分擷取受限，搜尋摘要交叉確認 8,1/8,2/9,1；其餘 Air 保留 unknown。無第三方程式碼、私有介面或系統修改。
## 設計
- IntelModelCatalog v1 是 bounded exact case-sensitive model map；t2Expected/nonT2Expected 是產品規格推定，不是真正晶片存在或 firmware evidence。actualT2Present / firmwareVersion nil。未知、非 Intel、Rosetta、mock、identity change、無/未知 battery、資料不完整、低於部署目標、已知 VM/desktop -> fallback；不根據型號數字範圍猜測。分類不是 macOS 官方相容清單：舊機跑新版 OS（例如 patcher）仍不能推定支援。
- IntelBackend conforms BatteryBackend，沿用 ReadOnlyBackend、SystemBatteryReader、HostIdentityReader；所有 execute 拒絕。讀取前後 host identity 比對；只在有效 research profile 觸發既有 SMC registry service discovery，排除 fixture report；無原生 SMC key access、T2 probe、sudo 或真實控制。BackendResolver.production 不變，所有 executionAuthorized=false。readback 狀態 unknown、無 request ID/revision。非原子採樣或真機認證。
- CLI --intel-diagnose 專屬 JSON v1，無額外參數；其他平台仍可輸出 fallback。新增 9 XCTest 方法、CI smoke，預計總計 244（P04-005 的 8 與本次 9 需本次 CI 驗證）。沒有真實 Intel battery hardware 證據；P04-007/008 先做充放電模擬驗收與實機 gate，不在無可信 restore/auth 下開放控制。
