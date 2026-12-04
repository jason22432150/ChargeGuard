# CG-P04-005 — Apple Silicon 唯讀後端
前置 CI #31 (47390702019) success，227 XCTest 方法。
- AppleSiliconBackend conforms BatteryBackend，重用 ReadOnlyBackend/SystemBatteryReader/HostIdentityReader；所有 execute 拒絕 controlUnavailable，readback 的 permission/supply unknown、無 applied ID/revision。獨立診斷入口，不改 BackendResolver.production 的安全預設。無私有 API、SMC key read/write、原生設定讀寫、sudo 或 Helper 安裝。
- AppleSiliconCapabilities 依 P04-002 compatibility report、讀取前後 HostIdentity 一致性、hardwareArchitecture（Rosetta 區分）、IOPS source/battery evidence 判定 nativeLimitResearch / legacySMCResearch / readOnlyFallback。macOS 26.4+ ARM 為研究候選，不宣告所有版本或機型支援；已知 VM/desktop、資料缺失、非 ARM、mock、identity changed、低於部署目標均 fallback。機型 heuristic、identity comparison 不是真機認證；report 包含原始 compatibility（候選不是有效 profile，identityChanged 時以 assessment.profile 為準）。
- 只對非 fallback profile 呼叫原有 SMC registry discovery，排除模擬 SMC 報告；服務存在不能提供任何 key capability。原生限制百分比、firmwareVersion nil；所有 availability/physicalMachineVerified/executionAuthorized=false。實際溫度仍沿用未驗證的 registry telemetry，不提升為熱保護證據。不同觀察並非原子硬體採樣。
- CLI --apple-silicon-diagnose 唯讀 JSON schema 1，無參數組合、無 mock CLI（以內部注入測試），包含 assessment/readback/optional smc，不採集序號、不上傳。非 Apple Silicon 或無電池亦可輸出 fallback，不宣稱支援。單一 caller 序列化；無背景 worker。
- 8 XCTest 方法與 CLI CI smoke，預計累計 235。原生功能研究沿用 CG-P04-001 已記錄來源，不新增或移植第三方程式碼；firmware 型號矩陣與實際控制能力仍待證據。P04-006 Intel read-only adapter 下一步。
