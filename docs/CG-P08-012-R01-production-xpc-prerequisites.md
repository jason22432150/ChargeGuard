# CG-P08-012-R01 — Production XPC 前置條件與架構決策研究

日期：2026-12-06
任務：CG-P08-012-R01
基準 Commit：`9b6b9b703c9a6b5a64c616bf74addf942d8388b5`
基準 CI：#105 / Run ID `47656644863` / Attempt 1 / Success
Workflow：`CG-P01 macOS read-only CI`
狀態：研究完成；部署型態、正式簽章身份及權限模型仍待專案擁有者決策。

## 1. 執行摘要

本任務只檢視現有 repository、既有 P08 設計及 Apple 官方文件，沒有新增 Swift API、XPC listener、LaunchDaemon/LaunchAgent、entitlement、簽章設定或實體控制程式。

### 已確認的技術事實

1. `Package.swift` 目前設定最低 macOS 13.0；Apple 的 `SMAppService` 可在 macOS 13+ 管理 Login Items、LaunchAgents、LaunchDaemons。
2. Foundation 的 `NSXPCConnection.setCodeSigningRequirement` 與 `NSXPCListener.setConnectionCodeSigningRequirement` 可在 XPC 層要求 peer 符合 code-signing requirement。Apple DTS 說明 NSXPCConnection 方案自 macOS 13 起提供，與現有 deployment target 相符。
3. XPC code-signing requirement 是 peer authentication 的 OS enforcement，不等於 session authorization、replay protection、active-console-user policy 或硬體操作授權。雙向通訊兩端都必須驗證各自的對端。
4. `SMAppService` 只管理服務註冊與系統授權狀態；`enabled` 表示服務已註冊且符合啟動資格，不代表 Helper 此刻健康或 XPC 可連線。
5. LaunchAgent 以登入使用者的 user context 執行；LaunchDaemon 在 system context 執行，通常是 root，且不應直接提供 GUI。LaunchDaemon 註冊後需管理員核准。
6. 專案目前沒有正式 Helper executable、LaunchDaemon/LaunchAgent plist、production entitlements、正式 Bundle ID/Team ID 或簽署與安裝流程。

### 本任務的架構建議

- 在實體控制 API 尚未驗證且沒有證據證明必須提升權限前，**不建立 root Helper、不註冊 LaunchDaemon，也不先安裝任何背景服務**。
- 若未來只需要單一登入使用者的非特權背景協調，優先評估 `SMAppService.agent(plistName:)` / LaunchAgent。
- 只有當逐機型驗證證明某項必要操作確實需要 system privilege，或明確核准需要跨使用者的單一 system-wide writer，才評估 LaunchDaemon；必須先定義最小權限、console-user policy、root-owned state 與管理員核准流程。
- `SMAppService` 是 macOS 13+ 的候選生命週期管理 API；是否採用及服務型態仍是待決策事項，不在本任務直接定案。

## 2. Repository 現況盤點

| 項目 | 現況 | 影響 |
|---|---|---|
| Minimum deployment target | macOS 13.0（`Package.swift`） | Foundation XPC signing API 與 SMAppService 的最低版本方向一致；仍未在 macOS 13 實機驗證 |
| App Bundle ID | `org.chargeguard.development`（`AppBundle/Info.plist`） | 開發識別，不是已核准的正式 App ID |
| Team ID | 未設定／未取得 | 無法產生或驗收 production signing requirement |
| Helper executable | 尚無獨立 executable target | `ChargeGuardHelperCore` 是 library，不是可部署的正式 Helper process |
| XPC | `ChargeGuardXPC` library 中只有 `AnonymousXPC` test endpoint | 同程序 PID/EUID fixture，不是 production authenticated Mach service |
| Peer authentication | `PeerAuthorization.productionScope()` 固定 denied | 不可建立 production session |
| SigningIdentity | 只產生候選 requirement 字串 | 不代表已驗證簽章或 OS enforcement |
| ServiceManagement | `ServiceManagementAdapter` 僅讀取 `SMAppService.status` | 沒有 register/unregister 或安裝副作用 |
| Service plist / entitlements | 未找到正式 LaunchDaemon/LaunchAgent plist 或 Helper entitlements | 無法註冊或啟動正式服務 |
| CI | `macos-15` 單一 runner；`swift build`、`swift test`、唯讀 smoke tests | 不驗證正式簽章、Mach service、SMAppService 註冊或跨架構相容性 |

既有 `docs/CG-P08-004-production-peer-security.md` 曾將 LaunchDaemon 列為候選。該文件同時明確標示尚未核准、尚未實作。本次研究將它保留為「若證明需要 system privilege 或 system-wide writer 才考慮」的條件式選項，不把候選升格為已決策架構。

## 3. XPC Peer Authentication

### 3.1 建議的雙向驗證方向

| 發起端 | 建立連線的 API | 必須驗證的對端 |
|---|---|---|
| ChargeGuard App | `NSXPCConnection(machServiceName:options:)` | Helper 的正式 code-signing requirement |
| Helper listener | `NSXPCListener` / accepted `NSXPCConnection` | App 的正式 code-signing requirement |

App 端在 `resume()` 前設定 `NSXPCConnection.setCodeSigningRequirement(helperRequirement)`；Helper 端在開始處理請求前，使用 `NSXPCListener.setConnectionCodeSigningRequirement(appRequirement)`，或在 delegate 接受連線時對該 `NSXPCConnection` 設定 requirement。實際採用的 API 位置須在未來的 macOS 13+ signed integration test 驗證。

Requirement failure 必須導致連線失敗或訊息不被交付，不能 fallback 到 Anonymous XPC、PID/EUID 相等、未驗證 socket 或 caller payload 自稱 verified。不得在同一 listener/connection 上重複疊加多個互斥的 peer requirement API；若需複合條件，先依 Apple 文件選定單一 requirement 表達式並測試。

### 3.2 身分資料不可由 payload 自我宣告

- `processIdentifier`、`effectiveUserIdentifier`、`effectiveGroupIdentifier`、`auditSessionIdentifier` 是 XPC connection metadata，可用於額外政策與診斷；不能單獨取代 code-signing enforcement。
- 不接受 IPC payload 提供 PID、UID、Team ID、Bundle ID、signature-valid boolean、authorization scope 或 helper role。
- XPC 簽章驗證只回答「對端是否符合此 code identity requirement」；仍須由 Helper 端執行 session nonce、sequence、request replay、command allowlist、capability、host binding 與操作安全檢查。
- 不把 `SecCodeCopyGuestWithAttributes` / PID lookup 當成主要 XPC authentication 路徑；優先使用 Foundation/XPC 內建 peer requirement enforcement。

### 3.3 macOS API 版本判斷

| API | 官方資料所示用途 | 本專案處置 |
|---|---|---|
| `NSXPCConnection.setCodeSigningRequirement(_:)` | 對 XPC connection 的 peer 強制 code-signing requirement | 首選候選；macOS 13+，與目前最低 deployment target 相容 |
| `NSXPCListener.setConnectionCodeSigningRequirement(_:)` | 對進入 listener 的 XPC connections 強制 code-signing requirement | 首選候選；須在 signed integration test 驗證 listener/connection 生命週期 |
| `xpc_connection_set_peer_code_signing_requirement` | XPC C API 的 peer code-signing enforcement | 可作低階替代研究；目前程式已採 Foundation NSXPC，不混用兩套 API |
| `SecCodeCheckValidity` | 驗證指定 code object 的簽章與 requirement | 不是目前首選的 XPC transport enforcement；只在未來診斷或特殊驗證需求另行評估 |

Apple DTS 對 NSXPCConnection code-signing enforcement 的說明指出此 API 自 macOS 13 起提供；XPC C API 的 `xpc_connection_set_peer_code_signing_requirement` 自 macOS 12 起提供。專案最低版本是 macOS 13，因此不需要為了此功能降低最低版本或改用 PID-only workaround。

## 4. Code Signing Requirement 與正式身份

### 4.1 目前不能定稿的欄位

| 欄位 | 現況 | 待決策／取得方式 |
|---|---|---|
| App Bundle ID | `org.chargeguard.development` | 正式發行識別待核准 |
| Helper Bundle ID / signing identifier | 不存在 | Helper target 與封裝設計完成後核准，且與 App 分開識別 |
| Team ID | 未提供 | 以實際簽署憑證與簽署產物確認，不使用範例值 |
| Distribution channel | 未決 | Developer ID、Mac App Store 或其他發行方式 |
| Designated Requirement | 尚無正式 signed artifact | 從每個發行通道的實際簽署產物擷取並審查 |

### 4.2 不採用手寫候選字串作為 production requirement

現有 `SigningIdentity.candidateRequirement` 產生的字串只是 parser/test 候選。Apple TN3127 說明 designated requirement 的條件會隨簽署身份及發行通道而異，並建議從預期發行方式的 Xcode signed artifact 擷取 requirement，而不是自行從零手寫。

未來簽署驗證至少要對 App 與 Helper 分別檢查：

1. 產物的 code signing identifier / Bundle ID。
2. Team ID 與簽署憑證類型。
3. 實際 designated requirement（`codesign --display -r - <signed-bundle-or-executable>`）。
4. App 端 requirement 能拒絕錯誤 Helper；Helper 端 requirement 能拒絕錯誤 App。
5. 正常更新後仍可互通；不同 Team ID、錯誤 Bundle ID、未簽署、簽章損壞及不相容發行通道均拒絕。

Apple TN3127 特別指出 Mac App Store 與 Developer ID 的預設 designated requirements 並非天然互相相容。若未來要同時支援兩種通路，必須設計並測試明確的 custom DR；不能假設相同 Bundle ID 就足夠。

## 5. Helper Deployment：Login Item、LaunchAgent、LaunchDaemon

| 類型 | 執行上下文 | 適用情境 | 主要限制 |
|---|---|---|---|
| Login Item | 使用者登入後啟動的 App | 啟動 UI / menu bar app | 不是 system-wide privileged writer |
| LaunchAgent | 目前登入使用者的 user context | 每位使用者自己的非特權背景工作 | 多使用者可能各有 instance；不能單靠每個 agent 的 NSLock 保證全機唯一 writer |
| LaunchDaemon | system context，通常以 root 執行 | 有證據證明需要 system privilege 或必須由單一系統服務協調全機資源 | 權限與攻擊面較大、無 GUI、管理員核准、必須嚴格綁定 authenticated client 與 active-user policy |

### 5.1 SMAppService

Apple 文件指出 macOS 13+ 可使用 `SMAppService` 管理 Login Items、LaunchAgents 與 LaunchDaemons。Helper executable 與 plist 必須依服務類型放在 App bundle 指定位置；LaunchAgent plist 位於 `Contents/Library/LaunchAgents`，LaunchDaemon plist 位於 `Contents/Library/LaunchDaemons`。`SMAppService.daemon(plistName:)` 與 `SMAppService.agent(plistName:)` 以對應 plist 名稱建立服務物件。

- LaunchDaemon 透過 `register()` 註冊後，須由管理員在 System Settings 核准，核准前不會啟動；核准後可於後續開機啟動。
- LaunchAgent 在目前使用者 session 中啟動；若需多使用者各自註冊，Apple 文件要求每個使用者在其 session 中呼叫註冊 API。
- `requiresApproval` 表示需要使用者處理或使用者撤銷了同意；不得視為服務可用。
- `enabled` 只代表註冊成功且符合啟動資格。仍須用 authenticated XPC handshake、版本檢查與健康狀態確認 Helper 真正可服務。
- `notFound`、`notRegistered`、`requiresApproval`、XPC 連線失敗或版本不相容時，控制能力保持 unavailable/denied。
- 不使用已 deprecated 的 `SMJobBless` 作為新架構預設；目前 `ServiceManagementAdapter` 只讀 status，不新增 register/unregister 呼叫。

### 5.2 服務型態的條件式建議

目前不決定 LaunchAgent 或 LaunchDaemon。選擇規則如下：

1. 如果功能可以由目前使用者權限完成，且不需要跨使用者的全機 writer，先選 LaunchAgent；不因為需要背景執行就升級 root。
2. 如果某項必要硬體 API 經逐機型驗證後證明需要 system privilege，或 BAT-102 多使用者支援明確要求全機單一 writer，再提出 LaunchDaemon ADR，並證明它實際需要的最小權限。
3. 如果硬體控制仍未獲准或沒有可驗證 API，維持目前 App 內唯讀/模擬架構，不安裝 Helper。
4. 不把 LaunchDaemon 當成 code-signing authentication 的替代品；即使以 root 執行，也必須驗證 XPC peer。

## 6. Active Console User 與多使用者風險

`SCDynamicStoreCopyConsoleUser` 可取得目前 primary console user 的名稱與 UID/GID，但 Apple 文件明確指出它不提供 fast-user-switched-out 的其他 console sessions。故不能把單一 primary console UID 當成完整的多使用者 session inventory。

既有 `ActiveUserPolicy.compare` 只是純 UID 比較函式，沒有可信的 OS console-user provider，也沒有處理多個 GUI session 的完整策略。若採 LaunchDaemon，必須在每個 session 建立及每次 mutation 前重新驗證連線 peer 與使用者政策；console user 不明、無人登入、快速使用者切換、UID 不一致或觀察過期，一律拒絕 mutation。不得只以 caller payload 的 UID 判斷。

多使用者政策尚待決定：

- 是否正式支援 Fast User Switching。
- 若有多個登入 session，哪個 session 可操作 device-wide battery policy。
- 使用者 A 設定的限制是否可由使用者 B 變更或解除。
- logout / lock screen / sleep-wake / app update 時如何撤銷所有 session。
- 全機 single-writer 與每使用者 UI preference 的優先權及衝突提示。

在上述政策與測試完成前，BAT-102 不可標示完成。

## 7. Least Privilege 與狀態儲存

- ChargeGuard App 維持一般使用者權限，不直接寫入 SMC、PowerUIAgent preference 或 system-owned state。
- 不因為未來可能要寫硬體就先加入 root entitlement、sudoers、特權 shell、SIP bypass 或 private entitlement。
- 若最終採 LaunchAgent，資料與 lock scope 先限定該使用者；不可宣稱它提供跨使用者 single-writer。
- 若最終採 LaunchDaemon，需另設計 root-owned state directory、固定路徑、owner/mode/no-symlink 驗證、OS-level exclusive lock、crash-consistent journal、backup/restore 與 anti-rollback/freshness strategy。現有 current-UID fixture store、SHA-256 checksum、NSLock 都不能替代這些控制。
- Helper 只提供固定 typed command allowlist，不暴露任意 shell、路徑、SMC key、CFPreferences domain/key/value 或 executable。
- Helper 權限範圍應逐項綁定經驗證的 hardware capability；任何未驗證機型、firmware、API、readback 或 restoration 均保持 denied。

## 8. 後續 Signed XPC Integration 驗收計畫（尚未執行）

未來進入 implementation 前至少完成：

1. 核准 App / Helper Bundle ID、Team ID、distribution channel 與更新/撤銷策略。
2. 產生實際簽署的 App / Helper，擷取並 review 各自 designated requirement。
3. App → Helper 與 Helper → App 雙向 requirement 正向測試。
4. 錯誤 Team ID、錯誤 identifier、unsigned、tampered signature、舊版/撤銷/不相容簽署通道負向測試。
5. XPC interrupted、invalidated、timeout、listener restart、Helper update 後 session 全部失效；不可自動 retry mutation。
6. LaunchAgent/LaunchDaemon 的 register/status/requiresApproval/revoke/unregister lifecycle test；只能在專用測試 VM/機器，先備份且明確核准。
7. Fast User Switching、logout、無登入使用者、console UID 變更及多 App instance 的 writer race test。
8. CI 增加實際 signed artifact 與 macOS 13+ XPC integration tests；不能以 macOS 15 單一未簽署 build 代替。
9. 保留所有 physical execution flags false，直到硬體能力、原始設定保存、獨立 readback、restore 與逐機型驗收全部通過。

本文件本身不要求執行任何終端機指令，也不更改使用者系統設定。

## 9. 決策紀錄

| ID | 決策 | 狀態 |
|---|---|---|
| ADR-012-01 | 最低 deployment target 暫維持 Package.swift 的 macOS 13.0 | 沿用現況；尚非額外產品支援承諾 |
| ADR-012-02 | XPC peer authentication 優先使用 Foundation NSXPC code-signing requirement，不用 PID/EUID-only | 技術方向建議；待 signed integration test |
| ADR-012-03 | 正式 App/Helper Bundle ID、Team ID、DR 與 distribution channel | 未決，需專案擁有者核准 |
| ADR-012-04 | LaunchAgent vs LaunchDaemon | 未決；依 root necessity 與 multi-user writer requirement 選擇 |
| ADR-012-05 | Root privilege | 不授予；目前沒有已驗證的必要性 |
| ADR-012-06 | Active console user / Fast User Switching policy | 未決；未知狀態 mutation 一律 denied |
| ADR-012-07 | Production root-owned journal / anti-rollback | 未決；不得以 fixture store 代替 |

## 10. 本任務驗收

- [x] 檢視 `Package.swift`、App Info.plist、XPC、PeerAuthorization、ServiceManagementAdapter、CI workflow 與 P08-004/010/011 文件。
- [x] 使用 Apple 官方文件核對 SMAppService、XPC code-signing enforcement、code signing requirements 與 console-user API。
- [x] 明確區分 authentication、authorization、service lifecycle、single-writer 與 hardware execution。
- [x] 記錄 LaunchAgent / LaunchDaemon 的條件式選擇規則及未決決策。
- [x] 保持 productionScope denied，沒有新增服務或實體寫入。
- [ ] 本文件 Commit 對應 CI 通過（提交後追蹤）。

## 11. Apple 官方參考資料

1. [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
2. [SMAppService.register()](https://developer.apple.com/documentation/servicemanagement/smappservice/register%28%29)
3. [Service Management — Login Items, LaunchAgents, LaunchDaemons](https://developer.apple.com/documentation/servicemanagement)
4. [NSXPCConnection.setCodeSigningRequirement(_:)](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement%28_%3A%29)
5. [NSXPCListener.setConnectionCodeSigningRequirement(_:)](https://developer.apple.com/documentation/foundation/nsxpclistener/setconnectioncodesigningrequirement%28_%3A%29)
6. [TN3127: Inside Code Signing: Requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)
7. [SecCodeCheckValidity(_:_:_:)](https://developer.apple.com/documentation/security/seccodecheckvalidity%28_%3A_%3A_%3A%29)
8. [SCDynamicStoreCopyConsoleUser(_:_:_:)](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorecopyconsoleuser%28_%3A_%3A_%3A%29)
9. [Apple DTS — Validating Signature Of XPC Process](https://developer.apple.com/forums/thread/681053)
10. [Daemons and Services Programming Guide — Designing Daemons and Services](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/DesigningDaemons.html)

## 12. 下一個子任務

**CG-P08-012-R02 — Service Model / Privilege Decision Matrix**

進一步比較 user LaunchAgent、system LaunchDaemon 與「暫不建立 Helper」三種方案，將 BAT-102 多使用者需求、全機 single-writer、PowerUIAgent 私有介面尚未證明的權限需求、更新/移除/復原流程及管理員同意成本整理成可供專案擁有者決策的 ADR。仍只做研究與 mock/文件，不建立或註冊服務。