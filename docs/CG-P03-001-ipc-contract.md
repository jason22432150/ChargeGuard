# CG-P03-001 — IPC 與 Helper 服務基礎
前置：P02 CI #15 (47331025805) success；108 XCTest 方法、6 情境/37 steps 的軟體驗收通過。硬體驗收另計。
## 模組與邊界
ChargeGuardIPC 依賴 Core，定義 version 1 typed request/response；ChargeGuardHelperCore 依賴 IPC/Core/Monitoring，但只建構 MockBatteryReader。兩者為 SwiftPM library，尚無獨立 process/listener、NSXPCConnection、launchd、SMAppService、root 或正式 signing。預設 statusOnly，只有 host 建構 simulation mode 時允許 mock；request 不可切換 mode。所有 executionAuthorized=false、peerAuthenticated=false、hardwareControlAvailable=false。沒有真機讀取或寫入端點。P03-002 將做非特權 in-process anonymous XPC 測試 transport；正式 listener 不得在 peer 驗證前發布。
## 協定
UTF-8 JSON 請求 <=4096 bytes、回覆 <=262144 bytes（暫定）。version=1、requestID=UUID、command 為 allowlist，只有 runScenario 接受必要 scenario（六種固定情境）；其他拒絕 scenario，包括 null。拒絕未知頂層欄位、錯誤版本/command/payload/ID、非 object、空及過大資料。回覆 version/requestID（無可用 ID 時省略）/ok/executionAuthorized；success 對應一個 payload、failure 僅穩定 error code。scenario report.passed 與 IPC ok 分開；傳輸成功不等於情境驗收成功。回覆的 UUID 僅 correlation，不是 replay 防禦、認證或授權。JSONSerialization/JSONDecoder 對重複鍵或數值 lexical 形式並非 canonical strict parser；目前只作程序內 mock codec，不可作真實安全邊界。正式 transport 前須嚴格處理 ambiguous keys、encoding/depth、大小/速率/並行上限、回覆驗證、deadline、request replay、簽名與 active user 授權。拒絕錯誤不回傳原始 payload。
## 命令
getStatus（預設可用）；getMockSnapshot（固定 holding，時間為本機取樣時間）；listScenarios；runScenario（最後三者只在 simulation mode）。沒有設定、路徑、shell、SMC、真實 telemetry、控制或 restoreSystem 指令。service 無持久化狀態、無網路、無 runtime driver。P02 一般操作的可信 ACK、復原及真實 executor 仍待後續。
## 驗收
新增 10 XCTest 方法，驗證 request roundtrip、payload/range/version/unknown fields、拒絕偽授權及控制指令、預設 status-only、mock snapshot、6 scenario parity/報告、response correlation/錯誤隔離及大小界線。現有 macos-15 CI 全部測試，無安裝/權限提升。BAT-086–095 僅 IPC schema 與模擬 dispatch 基礎，尚未完成 Helper 安裝、XPC 通訊、簽名、身份驗證、權限、持久化、重啟及卸載。Team ID、發行簽名及授權方式未定。
