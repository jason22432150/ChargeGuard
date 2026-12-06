# CG-P08-012-R03 — BAT-102 Multi-user Ownership & Session State Specification

日期：2026-12-06
任務：CG-P08-012-R03
前置任務：CG-P08-012-R01、CG-P08-012-R02
基準 Commit：`58e3e724cf5bef127a51861ff58ec0416fa5cc6e`
前置 CI：#107 / Run ID `47659901262` / Attempt 1 / Success
Workflow：`CG-P01 macOS read-only CI`
狀態：BAT-102 mock-only acceptance contract 完成；產品權限政策、正式服務型態及 production XPC 仍未核准。

## 1. 目的與範圍

本文件將 BAT-102「多使用者切換」整理成可測試的 session 與 machine-wide ownership 規格，涵蓋：

- machine-wide battery target ownership 與 per-user UI preference 分離。
- peer identity、active console user 與 user authorization policy 的責任邊界。
- Fast User Switching（FUS）、session handover、同時請求與 single-writer admission。
- logout、sleep/wake、daemon crash/restart、authorization revocation。
- operation in-flight 中斷、durable recovery 與 reviewRequired。
- mock fixture acceptance matrix 與 production release gates。

**本任務只定義文件與 mock fixture contract，不新增 Swift runtime、production transport 或服務部署。** 不建立/註冊 LaunchAgent、LaunchDaemon、XPC listener，不使用 root，不執行真實電池寫入。

## 2. 既有事實與限制

依 R01、R02 與 P08-011 security review：

1. 電池 target、native registration、原始設定快照與未完成操作是整台 Mac 共用的裝置狀態，不是每個登入帳號各有一份。
2. LaunchAgent 是 per-user process；FUS 時不同登入使用者的 Agent 可能同時存在，不能單靠多個 LaunchAgent 提供全機唯一 writer。
3. LaunchDaemon 是 system-wide service 候選，但通常以 root 執行；目前沒有證據證明 ChargeGuard 的 native target operation 必須使用 root，也沒有取得安裝 root daemon 的核准。
4. `SCDynamicStoreCopyConsoleUser` 提供 primary console user，不是 FUS 所有登入 session 的完整 inventory。不得以它宣稱已掌握所有登入中的使用者。
5. Repository 沒有 production Helper executable、正式 service plist、production XPC listener、OS-enforced peer signing identity 或 root-owned production journal。
6. `PeerAuthorization.productionScope()` 仍固定 denied；offline IPC v2、session manager、single-writer coordinator 與 durable store 都是同程序 fixture。
7. Fixture 的 current-UID ownership、advisory lock、SHA-256 checksum 與 SIGKILL 測試不能被描述成 production 跨 UID、anti-rollback 或 power-loss 保證。

本文件中的 synthetic/mock identity 不得冒充 OS authentication 或 production authorization。

## 3. 核心不變量

以下為本階段 mock contract 的強制不變量；production 是否採用仍需通過第 12 節核准與驗收。

| ID | 不變量 | 驗收意義 |
|---|---|---|
| MUI-INV-01 | 一台 Host 只有一份 machine-wide target state | A/B 不得各自保存互相衝突且都宣稱已生效的 target |
| MUI-INV-02 | UI preference 可 per-user；硬體 target 不可 per-user | 語言、視窗、通知偏好隔離；native target 全機共用 |
| MUI-INV-03 | mutation 必須由單一 logical coordinator 仲裁 | 同時最多一筆 mutation in-flight |
| MUI-INV-04 | active console UID 只是額外 session policy，不是 peer authentication | UID 相符不能取代 code-signing enforcement |
| MUI-INV-05 | caller 不得自行宣告 PID、UID、audit session、簽章或權限 | Production 只能使用 OS/XPC peer metadata |
| MUI-INV-06 | console user unknown、stale 或不符時 fail closed | 不得猜測、沿用舊 UID 或 fallback 放行 |
| MUI-INV-07 | console user、authorization epoch、service generation 或 host generation 改變時，舊 session 失效 | 必須重新 handshake |
| MUI-INV-08 | busy request 不排隊、不在稍後自動執行 | 第二筆 mutation 回覆 busy/denied |
| MUI-INV-09 | dispatch 前可證明未執行，才可標記 abortedBeforeDispatch | 不得把未知結果誤判為未執行 |
| MUI-INV-10 | dispatch 開始後若無法取得獨立 readback，進入 reviewRequired | 不自動 retry、rollback 或 restore |
| MUI-INV-11 | 使用者切換、登出或 session revoke 不會自動改動已驗證的 machine-wide target | 不因帳號離開而 restore 原設定 |
| MUI-INV-12 | journal、identity、host 或 readback 證據不可信時停止 mutation | 等待明確人工處理 |

## 4. 資料所有權模型

### 4.1 Machine-wide state

以下資料只屬於 Host，不屬於個別登入使用者：

- 已驗證的目前 native target 與 revision。
- 原始 native preference snapshot / restoration baseline。
- native registration 狀態及 capability evidence。
- 當前 operation、durable phase、request identity 與 recovery state。
- single-writer coordinator、replay ledger、fault latch。
- daemon/service generation 與全機 authorization policy revision。

### 4.2 Per-user state

以下資料可由各使用者分別保存：

- UI 語言、外觀、視窗位置與 menu bar 呈現偏好。
- 通知顯示偏好、提示收合狀態。
- 尚未套用的本機 policy draft / preview。
- 個人化顯示設定。

Per-user draft 必須標示「預覽／尚未套用」，不得顯示成目前 machine-wide target。

### 4.3 Target ownership

- User A 套用且獨立 readback 驗證成功的 target，屬於 machine-wide target；User B 登入後看到同一份狀態。
- User B 不會因登入而自動取得修改權；仍需通過明確 user authorization policy。
- User A 登出或切換至 User B，不會自動 restore User A 套用前的 snapshot。
- Restore 是獨立、明確授權的 machine-wide transaction，不是 logout/session cleanup 的副作用。
- 若目前 target 無法獨立讀回，狀態必須是 unknown/reviewRequired，不得沿用 UI cache 宣稱已生效。

## 5. 身分與 session binding

### 5.1 Production identity 必要輸入

未來 production transport 必須分開驗證：

1. **Peer code identity**：由 XPC / Security framework 的 OS-enforced code-signing requirement 驗證 App/Helper 對端。
2. **Connection metadata**：由 XPC connection 取得 process identifier、effective user identifier、effective group identifier、audit session identifier 等 OS 提供資訊。
3. **Active console observation**：由可信 OS provider 取得 primary console UID、observation generation 與 freshness。
4. **User authorization policy**：明確決定該本機使用者是否可修改全機 charge policy。
5. **Host/service binding**：確認 session 屬於目前 Host identity、protocol version、service generation 與 authorization epoch。

任何 caller payload 自報 UID/PID/Team ID/Bundle ID/audit session 或 `signatureValid=true` 均不得作為授權依據。

### 5.2 Fixture identity

Mock 測試可以使用 synthetic peer fixture，但欄位必須命名為 `fixturePeerIdentity` 或等效名稱，不能命名成 production-authenticated identity。

Fixture 必須輸出：

- `simulated=true`
- `productionPeerAuthenticated=false`
- `hardwareExecutionAuthorized=false`

Fixture 不讀取真實 XPC metadata，不呼叫 console-user API，不建立 OS session，也不代表跨 UID 隔離。

### 5.3 Session binding tuple

| 欄位 | 來源 / 用途 |
|---|---|
| sessionID | protocol 產生的唯一 session identity |
| nonce | 每次 handshake 新產生；不得跨 session 或 restart 重用 |
| peer UID / PID / audit session ID | Production 僅接受 OS/XPC metadata；fixture 使用 synthetic values |
| console UID + console generation | 綁定建立 session 時的 primary console observation |
| daemon generation | daemon restart 後舊 session 全部失效 |
| authorization epoch | user policy 變更或權限撤銷後舊 session 全部失效 |
| host identity / host generation | 不得將另一台 Host 的 session 或 journal 移植使用 |
| protocol version | 不相容版本拒絕建立 session |

每次 session establishment、mutation admission 及 dispatch 前，都必須確認 binding 仍與目前 evidence 一致。Session 不可跨 process、UID、audit session、console generation、daemon generation 或 authorization epoch 轉移。

## 6. Session state machine

### 6.1 狀態

| 狀態 | 意義 | 可否 mutation |
|---|---|---|
| absent | 尚未建立 session | 否 |
| active | handshake 與目前 policy/evidence 均通過 | 僅可進入 coordinator admission |
| revoked | 被 console switch、logout、sleep、policy change 等事件撤銷 | 否 |
| expired | nonce/session 時效或 protocol 規則失效 | 否 |
| denied | handshake 或 admission 條件不符合；不建立有效 session | 否 |

`revoked` 與 `expired` 是終止狀態。不得在原 session 上重新開啟；必須建立全新 session identity 與 nonce。

### 6.2 建立 session 的必要條件

只有下列條件全部成立才可建立 fixture session：

- peer fixture 明確列入測試 allowlist。
- protocol version 相容。
- peer UID 等於目前 fresh primary console UID。
- user policy fixture 明確授權該 UID；預設 policy 為 deny。
- host identity、daemon generation、authorization epoch 均符合 fixture baseline。
- recovery gate 為 clear，沒有未處理的 reviewRequired/fault latch。
- session capacity、nonce uniqueness、request rate 與既有 IPC v2 規則均通過。

Production 目前不滿足 peer identity、trusted console provider、正式 policy provider 等條件，因此仍然 denied。

### 6.3 每次 mutation 的再驗證

不得只在 handshake 時檢查一次。Mutation 必須在以下三個時間點驗證：

1. Session 建立時。
2. Coordinator admission 時。
3. Native dispatch 前的最後一道 serialized gate。

最後一道 gate 必須再次取得 fresh console observation，核對 UID、generation、authorization epoch、host/service generation、session nonce、request sequence、replay 狀態與 operation precondition。

如果 console observation 在 admission 後、dispatch 前改變，該 operation 不得 dispatch。

## 7. Machine-wide operation state machine

### 7.1 狀態與安全分支

主路徑：

`idle` → `prepared` → `dispatchStarted` → `acknowledged` → `verified`

安全分支：

- `prepared` → `abortedBeforeDispatch`：只有 durable evidence 能證明 dispatch marker 尚未建立、native call 尚未開始時。
- `dispatchStarted` → `reviewRequired`：執行結果未知、session 被撤銷或服務中斷。
- `acknowledged` → `reviewRequired`：尚未完成獨立 readback。
- 任一非 terminal phase → `reviewRequired`：readback mismatch、外部修改、journal 不確定或 evidence 不可信。

`verified` 與 `abortedBeforeDispatch` 是 terminal history；`reviewRequired` 是 mutation gate，必須由獨立 recovery/review 流程處理，不能自動解除。

### 7.2 Transition 規則

| Current phase | Event / evidence | Next phase | Side effect |
|---|---|---|---|
| idle | admission checks pass | prepared | 先持久化 request identity、intent、baseline 與原始 snapshot |
| prepared | 最後 dispatch gate 通過 | dispatchStarted | 先持久化 dispatch marker，再允許 executor 被呼叫 |
| prepared | revoke / switch / logout / sleep | abortedBeforeDispatch | 證明未 dispatch；釋放 writer |
| prepared | journal 狀態不確定 | reviewRequired | fault latch；禁止 dispatch |
| dispatchStarted | executor ACK | acknowledged | ACK 不等於成功 |
| dispatchStarted | revoke / crash / timeout / sleep | reviewRequired | 不 retry、不 restore；保留 review gate |
| acknowledged | 獨立 readback 精確符合 intent | verified | 更新 machine-wide verified target；釋放 writer |
| acknowledged | readback mismatch / unavailable | reviewRequired | 不宣稱成功、不自動 restore |
| verified | logout / switch / sleep | verified | 保留 terminal evidence；不重播、不自動 restore |
| reviewRequired | late ACK/readback | reviewRequired | 只附加原 operation evidence，不解除 gate |

所有 phase transition 必須由同一 coordinator 序列化。事件競態依 coordinator 的單一序列化順序決定；dispatch gate 必須重新檢查 fresh evidence，避免只依賴延遲通知。

### 7.3 Single-writer admission

- 一個 Host 同時間最多一筆 mutation in-flight。
- 第二個使用者或第二個 process 同時送 mutation 時，回覆 `busy` 或明確 denied；不排隊、不自動重試。
- busy/denied 不得觸發 executor，也不得改變 machine-wide target。
- 同一 request ID、舊 sequence、錯誤 nonce、錯誤 session 或錯誤 host 的 request，依既有 IPC v2 replay/validation 規則拒絕。
- 不可因 UI timeout、XPC reconnect 或使用者重新開啟 App 就重送上一筆 mutation。
- Fixture coordinator 的 NSLock/object ownership 僅證明同程序測試語意，不是跨程序或跨 UID production lock。

## 8. 多使用者事件處理規格

### 8.1 Fast User Switching：A → B

1. Trusted console observation 顯示 primary console UID 由 A 變為 B，或其 generation 改變。
2. 撤銷所有綁定舊 console generation 的 mutation sessions；A 的背景 App 即使仍存活也不得繼續 mutation。
3. 若 A 的 operation 尚在 prepared 且能證明未 dispatch，標記 abortedBeforeDispatch。
4. 若 operation 已 dispatchStarted 或 acknowledged，轉為 reviewRequired；不自動 retry、rollback 或 restore。
5. B 必須以自己的 OS peer identity、audit session、UID、fresh console evidence 及 user policy 重新 handshake。
6. B 的 session 不繼承 A 的 nonce、sequence、request ID、authorization 或 pending operation。
7. 已 verified 的 machine-wide target 保持不變，直到新的明確授權 transaction 改變它。

### 8.2 Background session

FUS 中切換出去的 A 可能仍有登入 session 與 process。Primary console UID 不等於所有 session 的 inventory。

- A 的舊 session 即使仍連線，也必須因 console generation/UID mismatch 被拒絕 mutation。
- 不可把「A 不再是 primary console user」描述成「A 已 logout」。
- 若可信 OS event 能精確識別某個 audit session logout，只撤銷該 session；若沒有可信 event，不推測該使用者的 session 已消失。
- 不需為了列出所有登入帳號而擴大 Helper 權限或掃描其他使用者 process。

### 8.3 Logout

- 精確 session logout event：撤銷對應 session。
- primary console user 變成 none/unknown：撤銷所有 mutation-capable sessions，新的 mutation 全部 denied。
- Logout 發生在 dispatch 前，只有可證明未 dispatch 才可 abortedBeforeDispatch。
- Logout 發生在 dispatch 後，進入 reviewRequired。
- Logout 不會自動 restore machine-wide target，不會刪除 durable journal，也不會自動清除 reviewRequired。

### 8.4 Sleep / Wake

Sleep：

- 撤銷所有 active sessions。
- 停止新的 mutation admission。
- prepared 且可證明未 dispatch 的 operation → abortedBeforeDispatch。
- dispatchStarted/acknowledged → reviewRequired。
- verified target 保持不變；不因睡眠事件自動改寫 native preference。

Wake：

- 增加 power/session generation；舊 session 一律失效。
- 重新取得 host、service、console-user 與必要唯讀 capability evidence。
- 若有未完成 operation 或 evidence 不一致，維持 reviewRequired/fault latch。
- 只有所有 recovery gate 清除後，才允許 fresh handshake；不恢復舊 session 或重播舊 request。

### 8.5 Daemon crash / restart

本節描述未來單一 system-wide service 的候選行為；目前沒有 daemon。

- Restart 必須產生新的 daemon generation；舊 session、nonce、connection 與 authorization context 全部失效。
- 不從 journal 重建舊 session，也不恢復舊 connection token。
- verified / abortedBeforeDispatch 保留 terminal history，不重播。
- prepared 且 durable record 明確證明沒有 dispatch marker，可結束為 abortedBeforeDispatch。
- dispatchStarted、acknowledged、phase 不明、journal bytes 不一致或 store freshness 不可信，一律 reviewRequired。
- daemon restart 不得自動再次呼叫 native executor。
- daemon health、XPC 可連線或 SMAppService enabled 都不能取代 operation readback。

### 8.6 Authorization / service revocation

以下任一事件都使舊 session 失效：

- user policy / operator allowlist 變更。
- authorization epoch 變更。
- App/Helper code-signing requirement 不符、簽章撤銷或 identity 變更。
- protocol/service version 不相容。
- daemon generation 改變。
- Host identity 不符。
- console observation unknown/stale/changed。
- storage/journal fault latch。

Revocation 前尚未 dispatch 的 operation 依安全證據 abort；dispatch 後進入 reviewRequired。不得因為新 session 建立成功就自動解除舊 operation 的 review gate。

## 9. Failure 與 fail-closed 行為

| Condition | Session | Operation | 新 mutation |
|---|---|---|---|
| console UID unknown / none | revoke 或 denied | 依 dispatch phase abort/review | denied |
| console UID mismatch / generation changed | revoke | 依 dispatch phase abort/review | denied |
| user policy 未授權 / 未配置 | denied | 不得新建 operation | denied |
| peer signing requirement failure | denied | 不得 dispatch | denied |
| audit session / process binding mismatch | revoke | 依 dispatch phase abort/review | denied |
| daemon/service generation mismatch | revoke all | pending operation review | denied |
| protocol version mismatch | denied | 不得 dispatch | denied |
| host identity mismatch | revoke | reviewRequired | denied |
| journal missing/corrupt/changed | revoke all + fault latch | reviewRequired/unavailable | denied |
| dispatch outcome unknown | revoke as required | reviewRequired | denied |
| independent readback mismatch | mutation gate faulted | reviewRequired | denied |
| XPC disconnect | connection/session invalid | 依 dispatch phase abort/review | fresh handshake only |

所有拒絕回覆只提供 coarse reason code，不洩漏其他使用者的 session、UID、request ID、nonce、journal 內容或 native snapshot。

## 10. Mock fixture contract

### 10.1 Fixture input

每個測試 case 必須明確提供：

- `fixtureID`、`hostID`。
- synthetic peer identity（UID、PID、audit session ID、簽章 fixture label）。
- console observation（UID / none / unknown、generation、freshness state）。
- user authorization policy（explicit allow/deny；預設 deny）。
- daemon generation、authorization epoch、power generation。
- protocol version、session nonce、request ID、sequence。
- operation phase、journal evidence、expected machine target revision。
- mock native snapshot、mock executor spy 與 independent readback result。
- deterministic monotonic clock；不得使用 wall clock 造成測試不穩定。

### 10.2 Fixture output

每次測試至少能斷言：

- session state 與 coarse denial reason。
- operation phase / recovery gate。
- executor invocation count。
- machine-wide target revision 是否改變。
- 是否有 replay、auto retry、auto restore。
- `simulated=true`、`productionPeerAuthenticated=false`、`hardwareExecutionAuthorized=false`。

### 10.3 Fixture isolation

- 不連接真實 XPC、launchd、ServiceManagement、console-user API、IOKit、SMC 或 native target API。
- 不建立 root-owned directory，不呼叫 sudo，不安裝/註冊背景服務。
- 不依賴真實 FUS、真實 logout、真實 sleep/wake 或真實 daemon crash。
- 使用注入的 event/evidence 驅動狀態機；每個測試建立獨立 fixture owner/store。
- 不把 fixture file lock、synthetic UID、fixture signing label 或同程序 NSLock 描述成 production security boundary。

## 11. BAT-102 Acceptance Matrix

以下是 R03 的 mock-only 驗收條件。它們是待實作的測試案例，不代表本 Commit 已執行這些測試。

| Test ID | Scenario | Expected result |
|---|---|---|
| BAT102-AC-001 | A/B 讀取同一 Host target | 兩者看到同一 machine-wide target revision |
| BAT102-AC-002 | A/B 設定不同 UI preference | 各自保存，互不覆蓋 |
| BAT102-AC-003 | 未配置 user policy | 預設 deny，不建立 mutation session |
| BAT102-AC-004 | console UID 與 peer UID 不同 | handshake/admission denied |
| BAT102-AC-005 | console UID unknown / none | 所有 mutation denied |
| BAT102-AC-006 | console observation stale | fail closed，不沿用快取 UID |
| BAT102-AC-007 | peer fixture identity 不在 allowlist | denied，executor count = 0 |
| BAT102-AC-008 | session 綁定 UID/PID/audit session/generation | 任一 binding 改變，舊 session 不可使用 |
| BAT102-AC-009 | console user A → B | A 的舊 session revoked |
| BAT102-AC-010 | FUS 後 A 的背景 App 繼續送 request | A mutation denied，不能影響 B 或 target |
| BAT102-AC-011 | B 取得新 session | 必須 fresh handshake、new nonce、explicit policy allow |
| BAT102-AC-012 | B 嘗試沿用 A 的 nonce/sequence/request | replay/session mismatch rejected |
| BAT102-AC-013 | A/B 同時送 mutation | 最多一筆 admitted，另一筆 busy/denied |
| BAT102-AC-014 | coordinator 已 busy 時第二筆 request | 不排隊、不稍後自動 dispatch |
| BAT102-AC-015 | prepared 時發生 user switch | 證明未 dispatch 後 abortedBeforeDispatch |
| BAT102-AC-016 | dispatchStarted 後發生 user switch | reviewRequired，executor 不得被第二次呼叫 |
| BAT102-AC-017 | 非 console background session logout event | 只撤銷可精確識別的該 session |
| BAT102-AC-018 | primary console logout / no console user | 所有 mutation sessions revoked |
| BAT102-AC-019 | prepared 時進入 sleep | abortedBeforeDispatch；無 executor call |
| BAT102-AC-020 | dispatchStarted/acknowledged 時進入 sleep | reviewRequired；不 retry/restore |
| BAT102-AC-021 | wake 後重用 sleep 前 session | denied；必須 fresh handshake |
| BAT102-AC-022 | daemon restart | daemon generation 改變；所有舊 session denied |
| BAT102-AC-023 | restart 時 journal 為 prepared、無 dispatch marker | abortedBeforeDispatch；不執行 native call |
| BAT102-AC-024 | restart 時 journal 為 dispatchStarted | reviewRequired；不重播 |
| BAT102-AC-025 | restart 時 journal 為 acknowledged、未 readback | reviewRequired；ACK 不當作成功 |
| BAT102-AC-026 | verified operation 後 logout/restart | terminal history 保留；不重播、不自動 restore |
| BAT102-AC-027 | independent readback mismatch | reviewRequired；target 不標示 verified |
| BAT102-AC-028 | 偵測到外部 native target 變更 | conflict/reviewRequired；不覆寫外部變更 |
| BAT102-AC-029 | authorization epoch 改變 | 舊 session 全部 revoked；需重新 handshake |
| BAT102-AC-030 | host identity 不符 | denied；不得使用其他 Host 的 session/journal |
| BAT102-AC-031 | service/protocol version 不相容 | denied；不得 fallback 到 anonymous transport |
| BAT102-AC-032 | journal missing/corrupt/changed 或 freshness unknown | fault latch；mutation denied |
| BAT102-AC-033 | revoke 與 dispatch 競態 | serialized gate 保證只有「未 dispatch abort」或「dispatch 後 review」其中一種，不可雙重執行 |
| BAT102-AC-034 | late ACK/readback 到達 reviewRequired operation | 只附加原 operation evidence，不解除 review gate |
| BAT102-AC-035 | UI 重新啟動或 XPC reconnect | 不重送舊 mutation；只能 fresh handshake / recovery lookup |

### 11.1 全域 assertions

所有 BAT102-AC 測試都必須同時滿足：

- 未通過 admission / dispatch gate 時，mock executor invocation count 不增加。
- 任一時刻 machine-wide in-flight mutation 數量不得大於 1。
- busy/denied 不改變 verified machine target。
- user switch/logout/sleep/restart 不會自動 restore。
- dispatch 後 outcome unknown 時不得自動 retry。
- reviewRequired/fault latch 存在時，不得接受新 mutation。
- 不同 user fixture 不得讀取彼此的 private UI preference 或 session secret。
- 所有測試輸出明確標記 simulated，production authorization 與 hardware execution 均為 false。

## 12. 尚待專案擁有者核准的產品決策

R03 定義安全預設與 mock contract，不代替專案擁有者核准下列事項：

| Decision ID | 決策 | 建議方向 | 狀態 |
|---|---|---|---|
| ADR-012-16 | BAT-102 的 FUS 承諾 | 先支援切換後 fresh handshake；不承諾背景 session 可控制 | 待核准 |
| ADR-012-17 | 哪些使用者可修改 machine-wide target | 由明確 user/operator policy 決定；不得只依 UID 或 admin 群組推定 | 未決 |
| ADR-012-18 | 使用者切換後 target 行為 | 保持已驗證的 machine-wide target，不自動 restore | 建議採用，待核准 |
| ADR-012-19 | 新 console user 是否可接手 | 重新 handshake 並重新授權，不繼承舊 session | 建議採用，待核准 |
| ADR-012-20 | 是否接受 root LaunchDaemon | 只有證明必要性且明確核准後才評估 | 未核准 |
| ADR-012-21 | 不接受 system-wide privileged service 時的 BAT-102 範圍 | 維持唯讀或限制為明確單一 session；不可宣稱全機 single writer | 待核准 |
| ADR-012-22 | session inventory | 不以 primary console UID 假裝完整 FUS inventory；只使用可信 OS event/provider | 待實作驗證 |

如果專案擁有者不接受 root LaunchDaemon，也沒有其他經驗證的 system-wide arbiter，則不能宣稱已支援跨使用者的實體控制。可保留多使用者 UI/唯讀觀測，但 mutation 必須 denied。

## 13. Production Gate（本任務不開啟）

進入 production XPC / Helper 前，仍須分別完成：

1. 正式 App/Helper Team ID、Bundle ID、designated requirement 與簽章/更新/撤銷政策。
2. 證明 native target API 的實際必要權限；不能因候選架構而先授予 root。
3. 由專案擁有者決定 BAT-102 使用者角色、FUS、handover 與 machine-wide target policy。
4. 若採 system-wide daemon，完成最小權限 threat model、管理員核准、root-owned state、journal durability、freshness/anti-rollback。
5. OS-enforced 雙向 XPC peer authentication、trusted console/session evidence provider 與負向測試。
6. 真正跨 process / 跨 UID 的 single-writer、replay、logout、sleep/wake、restart、crash 與 update/revocation 測試。
7. 每一支援機型的 native target registration、獨立 readback、原始設定 restore 與人工核准實機驗收。
8. 所有 production flags 在上述條件全部通過前保持 false/denied。

## 14. 本任務驗收狀態

- [x] 延續 R01/R02 已確認的服務與權限限制。
- [x] 區分 machine-wide target 與 per-user UI preference。
- [x] 定義 peer identity、console observation、authorization policy 與 session binding。
- [x] 定義 session state machine 與建立/再驗證條件。
- [x] 定義 machine-wide operation phase 與 single-writer admission。
- [x] 覆蓋 FUS、background session、logout、sleep/wake、daemon restart、authorization revocation。
- [x] 定義 dispatch 前 abort、dispatch 後 reviewRequired 與禁止自動 retry/restore。
- [x] 建立 35 個 BAT-102 mock-only acceptance cases 與全域 assertions。
- [x] 明確列出仍待專案擁有者決定的產品與權限政策。
- [x] 明確保持 production XPC、Helper、root service 與實體電池寫入 denied。
- [ ] 本文件 Commit 對應 CI 通過（提交後追蹤）。
- [ ] 將 BAT102-AC-001～035 落實為獨立 mock XCTest regression（後續任務，不屬本文件 Commit）。

## 15. 參考資料

- Apple XPC：<https://developer.apple.com/documentation/XPC>
- Apple SMAppService：<https://developer.apple.com/documentation/ServiceManagement/SMAppService>
- Apple SCDynamicStoreCopyConsoleUser：<https://developer.apple.com/documentation/SystemConfiguration/SCDynamicStoreCopyConsoleUser>
- ChargeGuard CG-P08-011 Offline Session Protocol Prototype：<https://github.com/jason22432150/ChargeGuard/blob/main/docs/CG-P08-011-offline-session-prototype.md>
- ChargeGuard CG-P08-011 Integration Security Review：<https://github.com/jason22432150/ChargeGuard/blob/main/docs/CG-P08-011-review.md>
- ChargeGuard CG-P08-012-R01 Production XPC Prerequisites：<https://github.com/jason22432150/ChargeGuard/blob/main/docs/CG-P08-012-R01-production-xpc-prerequisites.md>
- ChargeGuard CG-P08-012-R02 Service Model / Privilege Decision Matrix：<https://github.com/jason22432150/ChargeGuard/blob/main/docs/CG-P08-012-R02-service-model-privilege-decision-matrix.md>

## 16. 下一個子任務

**CG-P08-013-R01 — BAT-102 Mock Multi-user Session State Machine Tests**

將 BAT102-AC-001～035 依既有 offline IPC v2 / durable mock coordinator 架構分批實作成 XCTest regression。先建立 deterministic fixture event harness、machine-wide ownership 與 session invalidation 測試；保持 production transport、root Helper、service registration 與 physical control disabled。若實作中發現既有 offline coordinator 語意不足，先以新的 CG-P08-013 修訂處理，不修改既有已驗收範圍的安全保證。
