# CG-P08-012-R02 — Service Model / Privilege Decision Matrix

日期：2026-12-06
任務：CG-P08-012-R02
前置任務：CG-P08-012-R01
基準 Commit：`01b289d1db48332190acf99b200d48c41ec903dc`
前置 CI：#106 / Run ID `47658676761` / Attempt 1 / Success
Workflow：`CG-P01 macOS read-only CI`
狀態：決策矩陣與條件式架構建議完成；正式部署型態、使用者授權政策及 root 權限仍待專案擁有者核准。

## 1. 執行摘要

ChargeGuard 的電池與充電目標是**整台 Mac 共用的裝置狀態**，不是每個登入帳號各自擁有一顆電池。因此，若要支援 BAT-102「多使用者切換」，必須保證不同登入 session 的請求最終由同一個可信 writer 仲裁，不能讓每個使用者的 Agent 各自直接操作硬體。

Apple 官方 XPC 文件明確區分：
- LaunchAgent：每個登入使用者各有一個 process；Fast User Switching 時，每個使用者的 process 都可能繼續存在。
- LaunchDaemon：一個 system-wide process，以較高權限（root）執行；可以回應 user process 的 XPC 請求，但不能主動向 user process 發起連線。
- XPC Service：每個 client 各有一個 process，生命週期依附 client。

因此，LaunchAgent **不能單獨提供全機唯一 writer**；LaunchDaemon 是這些標準服務型態中最直接的全機仲裁候選，但同時帶來最高的權限與攻擊面成本。

### 本任務建議

1. **目前階段：不安裝 Helper、不註冊任何背景服務，維持唯讀監測與模擬。** 目前尚未證明 PowerUIAgent native target 或其他電池控制 API 在指定硬體/firmware 上可用，也未證明它需要 root。
2. **若 BAT-102 的完整多使用者控制仍是正式需求：** 在硬體 API、原始設定保存、readback、restore 與安全測試通過後，優先評估「一般使用者 App + 單一 system-wide LaunchDaemon」；由 daemon 擔任唯一 device writer，App 只透過雙向 authenticated XPC 送出 typed request。
3. **若專案不接受 root LaunchDaemon：** 必須明確縮小 BAT-102 的承諾，例如只支援單一登入 session，或在無法證明唯一 writer 時將實體控制維持 denied。不得把多個 LaunchAgent 加上 current-UID fixture lock 描述成全機單一 writer。
4. LaunchAgent 可作為每使用者的非特權背景功能，但不應直接承擔裝置層級 mutation。XPC Service 適合短生命週期、每 client 隔離工作，不適合本專案唯一持有 device-wide journal 的角色。

這是條件式架構建議，不是對 root 權限、LaunchDaemon 或實體控制的授權。

## 2. Repository 與需求現況

### 2.1 BAT 需求

README 的 BAT-102 定義為「多使用者切換」。BAT-086～095 涵蓋 Helper 安裝、缺失提醒、更新、卸載、獨立背景進程、launchd、權限管理、服務重啟、異常修復及 UI/背景協作。

目前 BAT-102 尚未有完整的正式 acceptance contract。既有 P03-007 只模擬 owner session、console UID 比對與切換撤銷，並明確不是 OS console session provider、XPC identity 或真實多使用者測試。

### 2.2 實際程式碼邊界

| 項目 | Repository 現況 | 本任務判定 |
|---|---|---|
| App | `chargeguard-app`，`LSUIElement=true`，Bundle ID 為 provisional `org.chargeguard.development` | 一般使用者 UI；不是正式簽章身份 |
| HelperCore | Swift library | 不是可部署的 Helper process |
| HelperService | 同程序的 typed request handler | 沒有 listener、Mach service 或跨程序權限 |
| XPC | `AnonymousXPC` test endpoint | same-process fixture，不是 production XPC |
| Peer authorization | `productionScope() == .denied` | Production 保持封鎖 |
| ServiceManagementAdapter | 只讀取 `SMAppService.status` | 沒有 register/unregister 副作用 |
| HelperLifecycle | 純狀態機、mock action | 沒有真實服務生命週期 |
| Service bundle | 沒有正式 Helper executable、LaunchAgent/LaunchDaemon plist 或正式 entitlements | 不具備安裝條件 |
| Fixture lock | current-UID 私有資料夾與 fixture advisory lock | 不能作跨使用者 root-owned writer |
| Production storage | 尚無 root-owned journal / anti-rollback witness | 不可宣稱 durable production ownership |

最低 deployment target 目前是 macOS 13.0。這與 `SMAppService` 的 macOS 13+ availability 相符，但不等於已在 macOS 13 實機驗證。

## 3. 服務型態決策矩陣

| 方案 | Process 範圍 | 權限 | 多使用者 / Fast User Switching | 全機單一 writer | 適用判斷 |
|---|---|---|---|---|---|
| 不建立 Helper | 每個 App session 各自執行 | 一般使用者 | 可各自唯讀，但無共同 mutation 仲裁 | 不提供 | **目前採用**；控制功能保持 denied |
| Login Item | 每位使用者登入時啟動 App/輔助 App | 該使用者 | 每個使用者可能各自啟動 | 不提供 | 只處理 UI 自動啟動，不作硬體 writer |
| LaunchAgent | 每位登入使用者一個 process | 該使用者 | FUS 時各 session 的 Agent 都可能存活 | 不提供全機唯一性 | 可做 per-user 背景功能；不得各自寫電池 |
| LaunchDaemon | 全系統一個 process | System context，Apple 文件描述為 root | 所有使用者 App 連到同一 daemon | **可由單一 daemon coordinator 提供** | BAT-102 完整控制的首選候選，但必須先證明必要性並取得明確核准 |
| XPC Service | 每個 client 一個 process，依附 client 生命週期 | 通常繼承所配置的 service context；不能單靠此型態取得全機 writer | 每個 App/client 可能啟動不同 instance | 不提供 | 不作 device-wide journal / 唯一 writer |

### 3.1 不建立 Helper

優點：
- 沒有 root 常駐服務、管理員核准或額外安裝面。
- 不需要先決定 Team ID、Helper Bundle ID、launchd label 與 service plist。
- 現有 read-only monitoring、simulation 與 UI 可持續開發。
- 不會在控制 API 未驗證時意外改動電池設定。

限制：
- 無法提供 production hardware mutation。
- 每個登入 session 的 App process 彼此獨立，不能宣稱已解決 BAT-102 全機 writer。
- 任何實體控制 UI 必須顯示 unavailable/denied，而非假裝已安裝 Helper。

### 3.2 LaunchAgent

Apple XPC 文件說明 LaunchAgent 每位登入使用者各有一個 process；Fast User Switching 時，每個使用者都可能保有自己的 Agent。Service Management 文件亦要求若 App 要替多個使用者註冊 LaunchAgent，必須在每位使用者登入並執行 App 時分別呼叫註冊 API。

適合：
- 每位使用者自己的通知、menu bar 輔助功能或非特權背景工作。
- 不涉及跨使用者共用的硬體寫入狀態。
- 明確只支援單一使用者 session 的功能。

不適合：
- 每個 Agent 都持有自己的 OperationJournal 或 NativeRestorationCoordinator，並各自寫入同一電池。
- 以 NSLock 或 current-UID 0600 lock 宣稱不同 UID 之間已排他。
- 以 primary console UID 查詢取代全機唯一 writer。

即使各 Agent 在 mutation 前檢查 primary console UID，切換出去的 Agent 仍然存在；若缺少共同的 system-wide 仲裁者，仍可能出現競爭與狀態不一致。LaunchAgent 可以拒絕非目前 console user 的請求，但不能取代單一全機交易 owner。

### 3.3 LaunchDaemon

Apple XPC 文件定義 LaunchDaemon 為一個 system-wide process，以 root 執行，能回應使用者程序的 XPC 請求，但不能主動連線到使用者程序。這與「一台 Mac 只有一個電池控制 writer」的需求最吻合。

候選責任：
- 持有唯一的 device-wide operation coordinator、journal、replay state 與 restoration snapshot。
- 對 App 提供固定 typed XPC methods，不提供 shell、任意路徑、任意 preference key 或 raw SMC。
- 透過 OS-enforced code-signing requirement 驗證 App；再依 connection metadata 與可信 OS console-user observation 執行額外 session policy。
- 對不同使用者的請求序列化；一次只允許一個 mutation in flight。
- 管理 daemon generation、authorization epoch、session invalidation 與 crash recovery。
- 對未知硬體能力、storage uncertainty、host mismatch、使用者切換與 readback mismatch fail closed。

成本與風險：
- Root 常駐服務擴大攻擊面；XPC method、解析器、狀態儲存與更新流程都屬高風險邊界。
- 需要正式簽章身份、Helper Bundle ID、plist、封裝位置、管理員核准、更新/卸載策略及 root-owned state。
- 不得提供 UI；由各使用者的 App 主動連線與呈現訊息。
- LaunchDaemon 存在不代表電池控制 API 可用，也不代表可以安全恢復未完成操作。
- 不可只因 BAT-102 存在，就先建立 root service；必須先證明控制 API 的必要權限與使用者需求。

### 3.4 XPC Service

Apple 文件指出 XPC Service 每個 client 都有自己的 process，client 結束後 service process 也會終止。它適合隔離單一 App 的輔助工作，但不會自然形成全機唯一服務。

若由多個使用者 App 各自啟動 XPC Service，就仍然是多個 process。除非再引入共同的 system-wide arbiter，否則無法滿足 device-wide single writer。因此本專案不選它作為唯一硬體控制服務。

## 4. 建議的分層架構

### 4.1 目前階段

```
User Session A                 User Session B
┌──────────────────┐           ┌──────────────────┐
│ ChargeGuard.app  │           │ ChargeGuard.app  │
│ Read-only / UI   │           │ Read-only / UI   │
│ Simulation       │           │ Simulation       │
└────────┬─────────┘           └────────┬─────────┘
         │                              │
         └────── No production writer ──┘

Production XPC: denied
Helper installation: absent
Physical control: denied
```

兩個登入 session 可以分別觀察與預覽，但不能各自套用控制策略。這是目前安全且可驗證的狀態。

### 4.2 未來若核准完整 BAT-102

```
User Session A                 User Session B
┌──────────────────┐           ┌──────────────────┐
│ ChargeGuard.app  │           │ ChargeGuard.app  │
│ UI + read-only   │           │ UI + read-only   │
└────────┬─────────┘           └────────┬─────────┘
         │ authenticated XPC            │ authenticated XPC
         └──────────────┬───────────────┘
                        ▼
              ┌─────────────────────┐
              │ One LaunchDaemon    │
              │ Peer / User Policy  │
              │ Single Writer       │
              │ Durable Journal     │
              │ Recovery Gate       │
              └──────────┬──────────┘
                         ▼
              ┌─────────────────────┐
              │ Approved Native    │
              │ Target Adapter     │
              │ (still gated)      │
              └─────────────────────┘
```

此圖是候選架構，不是已實作程式。App 不可繞過 daemon 直接呼叫 native writer；所有 mutation 必須經唯一 daemon coordinator。Read-only telemetry 可留在 App 端，避免為了讀取公開電源資訊就授予 root。

## 5. BAT-102 多使用者行為規格建議

### 5.1 裝置狀態與使用者偏好分離

- 電池 target、目前 native registration、原始 native preference、未完成 operation、recovery state 是**全機共用狀態**。
- UI 語言、視窗/選單偏好、通知呈現等可以是每位使用者自己的偏好。
- 不允許 User A 與 User B 各自保存一個互相衝突、都自認為已生效的 native charge limit。
- 由誰有權修改全機電池政策仍未決；不能因為 App 已通過 code-signing requirement，就自動授權每個本機帳號修改裝置狀態。

### 5.2 Active console user

候選政策：
1. 先完成 XPC peer code-signing enforcement。
2. 從 XPC connection 取得 OS 提供的連線身分資料，不讀取 caller payload 自報 UID/PID。
3. 從可信 OS provider 取得 primary console UID，將它作為額外 active-user policy；UID 比對不是 authentication。
4. 每次 session establishment、mutation admission 及 dispatch 前重新核對；UID unknown、無人登入、UID 不一致或 observation 過期，一律拒絕。
5. console UID 變更時，撤銷舊 session。新使用者必須重新 handshake，不繼承舊 session nonce、sequence 或權限。

重要限制：Apple 的 `SCDynamicStoreCopyConsoleUser` 只回報 primary console user，不會列出 Fast User Switching 中切換出去的其他 console sessions。因此它可以作為「目前 primary console user」政策輸入，但不能當成完整 session inventory。全機單一 writer 仍必須由唯一 daemon 保證。

### 5.3 使用者切換與操作中斷

| 事件 | 候選處置 |
|---|---|
| A 使用者切換為 B | 撤銷 A 的 session；B 重新 handshake；不自動重播或恢復 A 的操作 |
| A 的舊 App 仍在背景送 request | daemon 重新檢查 primary console UID，拒絕 A 的 mutation |
| A/B 同時送 mutation | daemon 單一 coordinator 序列化；第二筆拒絕 busy，不排隊自動執行 |
| 切換時沒有 pending operation | 保留全機已驗證的 native target；不因使用者切換而自行改動 |
| 切換時 operation 已 prepare / dispatch / ACK 但未 readback | 進入 reviewRequired；不得自動 retry、rollback 或 restore |
| logout / 無 console user | 撤銷所有 session；mutation denied |
| sleep / wake | 所有舊 session 失效；重新取得必要 host/user/service evidence |
| daemon crash / restart | 舊 session 全部失效；journal 未完成時進 reviewRequired，不自動重播 |

以上是待核准的產品行為提案，尤其「誰能修改全機設定」與「使用者切換後是否允許新使用者接手」尚未定案。

## 6. 權限與資料所有權

| 資料 / 能力 | 建議 owner | 原因 |
|---|---|---|
| UI preference / window state | 各使用者 App | 不需跨使用者共用 |
| Read-only battery telemetry | App / read-only monitor | 避免不必要的 root 權限 |
| Device-wide native target snapshot | 若採 daemon，由 system service 持有 | 全機只有一份原始設定 |
| Operation journal / replay ledger | 若採 daemon，由 root-owned private state 持有 | 跨 UID 共用且不可由一般使用者改寫 |
| Single-writer coordinator | 單一 daemon process | 避免每個登入 session 各自建立 writer |
| Peer signing identity | OS XPC enforcement + server policy | 不接受 caller payload 自我宣告 |
| Active user | OS console-user evidence + server policy | 只能作額外授權條件，不是簽章認證 |
| Physical execution | 仍 denied | 尚未完成逐機型硬體與 restore 驗收 |

若未來採 LaunchDaemon：
- state directory 必須固定在 system-owned 路徑，由 root 持有，目錄與檔案權限採最小必要設定。
- 禁止 user-writable path、symlink/hardlink、任意 caller path、任意檔案替換。
- exclusive lock、journal、replay identity 與 operation snapshot 必須由同一 daemon owner 管理。
- 現有 current-UID fixture store、SHA-256 checksum、NSLock、fixture flock 都不是 production root-owned security boundary 或 anti-rollback witness。
- 若無法證明 checkpoint freshness，必須 reviewRequired；不可只靠本機 checksum 宣稱可防惡意 rollback。

## 7. Service lifecycle 與故障矩陣

| 狀態 / 事件 | UI 顯示 | Mutation |
|---|---|---|
| Service notFound / notRegistered | Helper 未安裝或未啟用 | denied |
| requiresApproval | 等待使用者/管理員核准 | denied |
| enabled 但 XPC 不可連線 | Helper 不健康 | denied |
| XPC peer requirement 失敗 | 身分驗證失敗 | denied，無 fallback |
| protocol / Helper version 不相容 | 版本不相容 | denied |
| daemon restart / generation 改變 | 重新連線與恢復檢查 | 舊 session 全失效 |
| active console user unknown / changed | 使用者狀態不明或已切換 | denied / revoke |
| journal / lock / fsync uncertainty | 需要人工檢查 | fault latch |
| operation outcome unknown | 操作結果不確定 | 不 retry、不 restore |
| uninstall request with pending operation | 顯示尚未安全結案 | 阻擋自動清除 journal；提供人工處理 |
| all checks pass | 顯示 Helper 可用與已驗證能力 | 仍只開放明確核准的 typed scope |

`SMAppService.status == .enabled` 只代表服務已註冊且符合啟動資格，不能當成 Helper health check、XPC authentication 或硬體控制成功證據。必須另外完成 authenticated handshake、版本/daemon generation 檢查及必要唯讀 health probe。

## 8. 權限決策與未決事項

| ID | 決策項目 | 本任務建議 | 狀態 |
|---|---|---|---|
| ADR-012-08 | 目前是否安裝 Helper | 否；維持 read-only / simulation | 建議採用，待專案擁有者確認 |
| ADR-012-09 | 完整 BAT-102 的唯一 writer | 若需求維持，採單一 system-wide LaunchDaemon 候選 | 條件式建議，未核准 |
| ADR-012-10 | LaunchAgent 用途 | 僅 per-user 非特權背景功能，不直接寫電池 | 建議採用，未核准 |
| ADR-012-11 | XPC Service 用途 | 不作全機唯一 writer | 架構判斷 |
| ADR-012-12 | 電池 target 所有權 | 單一 machine-wide state；不可每使用者各自套用 | 建議採用，待產品政策確認 |
| ADR-012-13 | 可修改全機政策的使用者 | active console user 身分檢查之外，仍需明確角色/授權政策 | 未決 |
| ADR-012-14 | Root 必要性 | 尚無 native API 證據證明需要 root；不得先授予 | 未決，必須由實機/API 證據決定 |
| ADR-012-15 | Fast User Switching | 舊 session 撤銷；只允許符合 active-console policy 的新 session | 建議採用，待實機驗證 |

### 必須取得專案擁有者決策的事項

1. BAT-102 是否必須支援 Fast User Switching 中多個同時登入的帳號，還是只要求使用者切換後可重新使用 App？
2. 是否接受為了全機唯一 writer 而安裝 root LaunchDaemon，並由管理員核准？
3. 哪些本機使用者有權修改全機共用的 charge limit？僅 Mac 管理員、目前 console user，或指定 operator？
4. 使用者切換時，已套用的全機 target 是保持不變，還是要求明確 handover？本任務建議保持不變，絕不自動 restore。
5. 如果不接受 root daemon，是否接受將 BAT-102 的實體控制部分延後，維持 read-only？

本任務不代替使用者回答上述產品/權限決策。

## 9. 後續實作 Gate

在任何 production Helper 實作之前，至少需要：

1. 精確的 Apple Silicon / Intel 型號、OS build、firmware 與 native API capability evidence。
2. 證明目標 native operation 的實際必要權限；不能只因第三方程式以 root 執行就推定 ChargeGuard 也需要 root。
3. 正式 App / Helper Bundle ID、Team ID、distribution channel、designated requirement 與更新/撤銷政策。
4. BAT-102 active-user、權限角色、全機設定所有權與 Fast User Switching acceptance。
5. 唯一 daemon owner、root-owned state、durable transaction、replay protection、freshness/anti-rollback 策略。
6. XPC 雙向 code-signing enforcement 與不同簽章/不同版本的負向測試。
7. daemon crash、session revoke、logout、sleep/wake、update、uninstall、磁碟錯誤與 operation uncertainty 的 fail-closed 測試。
8. 逐機型明確授權的 readback / restore 實機驗收；所有 physical-control flags 在此之前保持 false。

## 10. 本任務驗收

- [x] 讀取 README 的 BAT-086～095、BAT-102 需求與現有架構。
- [x] 盤點 Package.swift、App Info.plist、HelperCore、HelperService、XPC、PeerAuthorization、ServiceManagementAdapter、HelperLifecycle 及 fixture ownership。
- [x] 依 Apple 官方 XPC 文件比較 LaunchAgent、LaunchDaemon、XPC Service 的 process scope。
- [x] 依 Apple SMAppService 文件確認 macOS 13+、LaunchAgent per-user registration、LaunchDaemon approval。
- [x] 依 Apple console-user API 文件確認 primary console user 不等於完整 FUS session inventory。
- [x] 建立無 Helper / Login Item / LaunchAgent / LaunchDaemon / XPC Service 的決策矩陣。
- [x] 明確記錄 BAT-102 的 device-wide state、single writer、active user 與未決權限政策。
- [x] 維持 productionScope denied；未新增 Helper、plist、entitlement、XPC listener、服務註冊或硬體寫入。
- [ ] 本文件 Commit 對應 CI 通過（提交後追蹤）。

## 11. Apple 官方參考資料

1. XPC — Service type / process environment / LaunchAgent、LaunchDaemon 與 XPC Service：
   https://developer.apple.com/documentation/XPC
2. SMAppService — macOS 13+ LoginItems、LaunchAgents、LaunchDaemons：
   https://developer.apple.com/documentation/ServiceManagement/SMAppService
3. SMAppService.register() — LaunchAgent per-user registration 與 LaunchDaemon admin approval：
   https://developer.apple.com/documentation/ServiceManagement/SMAppService/register()
4. SCDynamicStoreCopyConsoleUser — primary console user，非所有 FUS sessions：
   https://developer.apple.com/documentation/SystemConfiguration/SCDynamicStoreCopyConsoleUser
5. Service Management — Login Items、LaunchAgents、LaunchDaemons：
   https://developer.apple.com/documentation/ServiceManagement

## 12. 下一個子任務

**CG-P08-012-R03 — BAT-102 Multi-user Ownership & Session State Specification**

將 BAT-102 的需求轉成可測試狀態機與 acceptance contract：machine-wide target ownership、active console user、session handover、Fast User Switching、同時請求、logout、sleep/wake、daemon restart、operation in-flight 與 recoveryRequired。仍只做文件與 fixture 規格，不建立或註冊 Helper、不開放 production XPC、不做實體電池寫入。
