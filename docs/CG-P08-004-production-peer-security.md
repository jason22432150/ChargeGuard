# CG-P08-004 — Production XPC 身分驗證、單一寫入者與 Helper 安全設計
日期：2026-12-06。前置 CG-P08-003 commit 4b49eb859945a7f6e392ab40087a6483bef5fb95；CI #77 (47596688680) success。

## 1. 結論
Production XPC 尚未實作。本任務只完成公開 API 研究、威脅模型、執行順序及候選 code-signing requirement parser 測試；`PeerAuthorization.productionScope()` 必須維持 `denied`，不建立 Mach service、不註冊 LaunchDaemon、不安裝 root Helper、不開放真實控制。
優先採用 Apple Foundation 公開 XPC code-signing enforcement，而不是自行以 PID/EUID 比對當成身分驗證：
- Helper listener 對 incoming client 設定 `NSXPCListener.setConnectionCodeSigningRequirement`，或在接受連線時於 `NSXPCConnection` 設定 requirement，必須在 resume 前完成。
- App outgoing connection 以 `NSXPCConnection.setCodeSigningRequirement` 驗證對端 Helper，必須在 resume 前完成。
- 上述 API 自 macOS 13 起提供，與 Package.swift 最低 macOS 13 相符。
- 真正 app/helper Bundle ID、Developer ID Team ID、簽章類型、helper label 及安裝路徑尚未由專案擁有者決定，不能把目前 provisional `org.chargeguard.development` 或任何範例值當成 production 身分。

## 2. XPC 信任方向

### App 驗證 Helper
App 建立 `NSXPCConnection(machServiceName:options:)` 後，設定 Helper 的 requirement，再 resume。連線失敗或 code-signing requirement failure 一律拒絕，不 fallback anonymous XPC、PID 比對或未驗證 socket。

### Helper 驗證 App
Helper 建立 LaunchDaemon listener，在開始接收請求前設定 App 的 requirement。每個 request 的 peer 身分由 OS/XPC enforcement 提供，不接受 payload 中的 PID、UID、Team ID、Bundle ID、signature verified boolean 或 authorization scope。listener requirement 失敗時不接受連線。

### Requirement 範本
`SigningIdentity.candidateRequirement` 目前產生：
`anchor apple generic and identifier "<bundle-id>" and certificate leaf[subject.OU] = "<team-id>"`
Team ID 必須加引號；Apple DTS 曾記錄 Team ID 以數字開頭時，未加引號可能造成 requirement parser 語法錯誤。此範本仍是候選條件，不等於已驗證實際 app/helper 簽章。App 與 Helper 必須使用不同 bundle identifier、同一已核准 Team ID；發行方式（Developer ID 或 Mac App Store）確定後，需依實際 designated requirement 再 review。

### 不採用 PID 直接認證
`NSXPCConnection.processIdentifier`、`effectiveUserIdentifier`、`effectiveGroupIdentifier` 及 `auditSessionIdentifier` 是連線 metadata，不應單獨作為簽章身分證明。Apple 的 Security 文件指出 PID guest lookup 存在競態；本設計不以 PID-only 的 `SecCodeCreateWithPID` 取代 XPC code-signing enforcement。若日後需要額外 audit token 細節，需採用 Apple 支援且可由實際 XPC message 取得的 audit token 路徑，另做版本驗證，不從 caller payload 取得。

## 3. Console user 與權限
- 先以 XPC code-signing requirement 驗證 app/helper 身分。
- 再以 `SCDynamicStoreCopyConsoleUser` 取得 primary console user，將連線 EUID 與 console UID 比對作為額外 session policy；UID 比對不是 authentication。
- Apple 說明此 API 只回報 primary console，不涵蓋 fast user switching 的其他 console session。無法確認唯一 active console user、無使用者登入或 session 不一致時，所有 mutation scope fail closed；不得猜測使用者。
- 不接受 root caller、其他使用者或未核准 bundle 透過改寫 payload 提升權限。
- Read-only status 與 mutating scope 分離；未完成全部 physical-control gates 前 production scope 全部 denied。

## 4. Helper 啟動與生命週期
- 候選採 macOS 13+ `SMAppService.daemon(plistName:)` 管理 LaunchDaemon。Apple 文件指出 LaunchDaemon 在 system context 執行，可能以 root 身分運作；register 需管理員核准，核准後 launchd 可在後續開機啟動。
- App 只負責向 ServiceManagement 提出註冊/取消註冊請求，必須先顯示 Helper 的用途與權限。系統狀態以 SMAppService.status 觀測；register/unregister 失敗或 requiresApproval 不能假裝成功。
- Helper 必須位於 app bundle 的正確 ServiceManagement 位置，由系統註冊；不從 user-writable path 複製可執行檔到 root 目錄、不用自訂 sudoers、不手動 bootstrap 未簽章 plist。
- Helper 未核准、停用、卸載、版本不符、XPC 中斷或重新啟動時，控制功能立即 unavailable。讀取/控制 scope 不得因 app 重連而自動恢復。
- Helper 的正式安裝、升級、移除、Team ID、launchd label、plist、signing/hardened runtime/entitlements 都尚未實作或決定。

## 5. Single-writer 與跨程序 ownership
現有 `NSLock` 只保護單一 process/instance；OperationJournal、NativeRestorationCoordinator、ControlSessionCoordinator 尚無 OS 級 cross-process lock。RequestSecurityGate 的 requestID cache 只存在記憶體，Helper restart 後會清空；CG-P08-009 已完成 opt-in fixture durable replay ledger（CI #92/#93）；預設未注入時仍是 process-local cache。Fixture 不是 production 安全邊界。CG-P08-010 正在定義正式 authenticated session 協定，production 仍 denied。Production 不得沿用此 cache 當作 durable replay defense。
未來必須同時具備：
1. launchd 對固定 service label 的單一 daemon lifecycle。
2. root-owned private state directory（目錄 0700、檔案 0600、root owner、禁止 symlink/hardlink、不接受 user-controlled path）。
3. daemon 啟動後取得固定 lock file 的 OS-level exclusive lock（例如 `flock(LOCK_EX | LOCK_NB)`），lock FD 持有整個 writer lifetime；lock failure 即不啟用 mutation。
4. XPC authenticated session + server-issued session ID/nonce + monotonic request sequence；caller 不能自行宣稱 session/sequence 已驗證。
5. 每個 mutation 的 request ID、session ID、sequence、operation、host binding 及 checkpoint 必須在 side effect 前 durable commit；replay ledger 必須跨 helper restart 有效。
6. 單一 typed command dispatcher，所有 writer request 經同一 coordinator；UI 不直接操作 preference、SMC 或硬體。
7. 跨 app instance、跨 user session、跨 process 的 ownership 只能由 daemon 持有；不能依靠 NSLock 或每個 XPC connection 自己建立 coordinator。

## 6. Crash recovery / shutdown / uninstall
- 每次 mutation 先 durable prepare，再呼叫唯一 executor，保存 ACK，最後做獨立 readback。任何 crash point、ACK uncertain、readback missing、host change 或外部 preference change，重啟後都進入 reviewRequired。
- 啟動時不得 replay prepared/acknowledged/restorePrepared operation，不得因 launchd KeepAlive 或 app reconnect 自動套用/復原。
- 重新讀取 host binding、原始 snapshot、當前 native state、helper code identity 及其他控制器狀態；無法證明安全時要求人工處理。
- app disconnect、helper interruption、sleep/wake、logout、fast user switching、service unregister、app update/uninstall 均不能假設可以執行 graceful restore。不得依賴 termination handler 作為唯一安全機制。
- 若存在未完成或 conflict snapshot，移除 Helper 前必須先顯示未復原狀態及手動處理指引；不得刪除 journal 或在不確定狀態下自動 restore。具體政策待 P08-006/008 設計。

## 7. Least privilege / IPC contract
- UI app 不使用 root；只有獨立 helper 擁有經審查的最小必要權限。
- XPC protocol 僅提供固定 typed methods；不接受 shell command、任意 executable、檔案路徑、raw SMC key、任意 CFPreferences domain/key/value、caller-selected helper mode、caller-supplied authorization flag。
- Helper 只公開需要的單一功能；每個 mutation 都需 server-side policy、console user、session owner、capability evidence、snapshot、thermal/sleep constraints 及 explicit operator approval。
- Audit log 僅記錄 bounded event / command class / result，不記錄序號、UUID、raw request、PID、UID、完整 preference 或電池個資。
- 不新增 disable SIP/FileVault/Gatekeeper、private entitlement、task_for_pid、注入 powerd、重啟 powerd、sudoers 或 root shell 路徑。

## 8. 本任務測試
- 新增 Security framework requirement parser 測試，驗證 App 與 Helper 的候選 requirement 語法可被解析，特別涵蓋數字開頭的 Team ID。
- 新增 RequestSecurityGate restart-boundary characterization，證明目前 replay cache 不是 durable，並確認 productionScope 仍 denied。
- CI 仍只執行 anonymous same-process XPC、mock service、parser 測試；沒有實際 code-signature peer enforcement、Mach service、SMAppService register、root daemon 或跨程序 lock。
- 本次不變更 production XPC code，不安裝 Helper，不請求管理員核准，不開放任何寫入。

## 9. 下一步 CG-P08-005
建立其他電池控制器/充電上限來源的唯讀衝突偵測與 capability isolation，先列出 macOS 原生 Charge Limit、Optimized Battery Charging、第三方工具與 adapter power state 的衝突矩陣。確認單一 writer 及 XPC security gate 後，才進入 native backend prototype。
