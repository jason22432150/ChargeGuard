# CG-P08-010 — Production Authenticated Session & Replay Protocol Design

日期：2026-12-06。
狀態：R01 協定與威脅模型設計通過 CI #94（Run ID `47621509238` / Attempt 1 / Success，Commit `de5e98758261b9aaf8849db4cb0990189f770b27`）；R02 狀態轉移與故障矩陣通過 CI #95（Run ID `47630082084` / Attempt 1 / Success，Commit `29391601f2f1907ff4cc2d06b1d8bad1da216c0f`）；R03 安全審查待 P08-009-R07 CI 驗證後接續。
P08-009-R06 結案文件通過 CI #93 / Run ID `47620562685` / Attempt 1 / Success，Commit `dc5f7f6326a626b7473735018931fbe5bc0efdeb`。
前置任務：CG-P08-009-R05，Commit `4aace3579dfa49ba57a0894864bdd3c217c5eadc`，CI #92 / Run ID `47619665219` / Attempt 1 / Success。

## 1. 目標

在不啟用 Production XPC、不安裝 Helper、不修改電源設定的前提下，定義未來 Production XPC 的 authenticated session、server-issued nonce、request sequence、durable admission 與 replay recovery 協定，避免把 fixture ledger 誤用成正式安全邊界。

## 2. 現況與已知限制

- `RequestSecurityGate` 目前可選擇接入 fixture durable replay ledger。
- Fixture ledger 只保護 cooperating fixture owner；logical sequence 不是 TPM/NV counter，也不是硬體單調計數器。
- Fixture storage 位於 current-UID 0700 directory，lock/checkpoint 0600；不可視為 root-owned production state。
- `PeerAuthorization.productionScope()` 固定回傳 `denied`。
- `AnonymousXPCServer` 是 anonymous listener、same-process fixture，並未驗證 code signature。
- App/Helper bundle identifier、Team ID、發行簽章類型、LaunchDaemon label、正式安裝與 state directory 尚未核准。
- 不得將 caller payload 的 PID/EUID/Team ID/Bundle ID/verified flag 當作 OS 身分證據。

## 3. 本任務範圍

只做 protocol design、threat model、state transition、failure matrix、資料模型與測試規格。不得：
- 建立或啟用 production Mach service / XPC listener。
- 建立或註冊 LaunchDaemon / SMAppService。
- 安裝 root Helper、建立 root-owned state directory。
- 設定任何正式 Team ID / Bundle ID / signing requirement。
- 開放 status / simulation / mutation production scope。
- 連接 PowerUIAgent、寫入 SMC 或電池偏好設定。

## 4. 必須定義的協定

1. OS-enforced peer identity：由 XPC code-signing requirement 驗證 App/Helper 對端；payload 不得自我宣告驗證結果。
2. Session establishment：Helper 成功驗證 peer 後，由 server 產生 session identifier 與高熵 nonce；client 不得自行指定或重用。
3. Request envelope：包含 protocol version、request ID、server-issued session reference、client sequence、typed command 與必要的 operation digest；禁止任意路徑、shell、SMC key、任意 preference key/value。
4. Admission order：驗證 peer/session/sequence/command/capability/host binding，先 durable commit admission，再 dispatch；任何 storage uncertainty 均 fail closed。
5. Sequence policy：定義 strict next-sequence、duplicate、gap、out-of-order、session expiry、session rotation 與 restart 行為；明確區分 request ID replay 與 sequence replay。
6. Crash recovery：prepare/commit/ACK/readback 狀態如何恢復；不得在重啟後自動重播 side effect。
7. Ownership：單一 daemon writer、root-owned private state、跨程序 lock 與 journal 的責任分界。
8. Revocation：App/Helper 更新、簽章改變、logout、fast user switching、console UID 改變、Helper 重啟與卸載時的 session invalidation。
9. Privacy：最少化持久化欄位、保留期限、診斷輸出及不得記錄的識別資料。
10. Capability separation：status-only、simulation-only 與 future mutation scope 完全分離；未完成實機驗收前 mutation 永遠 denied。

## 5. Threat / failure matrix

至少涵蓋：
- 未簽署或錯誤 Team ID / Bundle ID 的 peer。
- 有效簽章但非預期版本或遭撤銷的 peer。
- 偽造 session ID、nonce、sequence、request ID。
- 同一 request 重送、sequence 重送、sequence gap/out-of-order。
- 兩個 App instance 同時送出請求。
- Helper crash 發生在 durable commit 前、commit 後 dispatch 前、dispatch 後 ACK 前、ACK 後 readback 前。
- state file symlink/hardlink、owner/mode 錯誤、checksum/schema mismatch、容量耗盡、fsync/rename 不確定。
- Host identity 變更、OS 更新、使用者切換、Helper 更新或回滾。
- system clock regression；不得把 wall clock 當 replay sequence。
- production state restore from stale backup；不得讓舊 checkpoint 回滾已接受序號。

## 6. 驗收條件

- 文件清楚區分 OS authentication、session authorization、replay admission、operation journal 與 physical-control authorization。
- 所有 session 欄位均標明由誰產生、誰可讀寫、何時輪替與何時失效。
- 每種 crash point 都有 fail-closed 或人工復原策略。
- 不以 fixture logical sequence、SHA-256 checksum、UID advisory lock 宣稱可抵抗惡意 rollback。
- 不宣稱本機 logical sequence 能抵抗惡意 rollback；若威脅模型需要獨立 monotonic source 或 witness，另行評估並經專案擁有者核准。ChargeGuard 尚未選定 TPM、外部 witness 或其他額外架構。
- `productionScope()` 與所有 physical execution flags 維持 denied/false。
- 完成文件與 review checklist 後，才可另開 implementation task；Team ID、Bundle ID、簽署與安裝決策須先取得專案擁有者核准。

## 7. 子任務

- CG-P08-010-R01：協定與威脅模型設計。
- CG-P08-010-R02：狀態轉移與 crash/failure matrix。
- CG-P08-010-R03：安全審查清單與未決決策整理。
- 本任務不包含 Production XPC implementation。


## 8. R01 — 候選協定 v2（設計，不是現行 wire protocol）

### 8.1 信任層次與不變量

| 層次 | 權威來源 | 不足時的處置 |
|---|---|---|
| Transport authentication | OS XPC code-signing enforcement，App/Helper 雙向 | 不建立可用 session；無 anonymous fallback |
| Session authorization | Helper 端連線 context、OS 提供的 console user evidence、版本與 server policy | denied |
| Replay admission | Helper 端 session state、strict next sequence、持久化 request identity | 不 dispatch |
| Operation admission | 單一 writer、journal、原始設定、host/capability/thermal evidence、明確操作許可 | denied 或 reviewRequired |
| Hardware outcome | 專用 executor ACK 加獨立 readback | 不宣告成功；不自動重播 |

目前所有 Production 權限仍 denied；本文件中的 future status-only / mutation scope 只是設計名稱。現行 IPC v1 和 anonymous same-process test 保持不變，不協商降級至 v1，不使用 v1 的 caller scope 作為 production authorization。

### 8.2 建立 Session

1. 雙端預先設定各自核准的 code-signing requirement，透過 OS enforcement 驗證對端；在已驗證的 connection context 才能處理 handshake。設定 requirement 本身不等於已驗證成功。尚未驗證 OS 行為前，實作不可解鎖 production。
2. Client 送出有界且不含權限宣告的 openSession：固定協定版本及相容性版本資料。版本資料只是相容性輸入，不是簽章證據；正式版本/撤銷政策須獨立於 caller 自報版本。
3. Helper 確認 active console user、核准身份、版本政策、daemon owner、checkpoint recovery 和 session 容量。任何未知、root caller、console ambiguity、storage fault 一律拒絕。
4. Helper 使用系統 CSPRNG 生成 session ID 及至少 256-bit nonce；亂數失敗或 collision 不建立 session。nonce 只在該已驗證連線回傳及記憶體保存，不寫入 log、diagnostics 或偏好設定。
5. Helper 記錄連線專屬的 server-side context、daemon generation、authorization epoch、host evidence、scope 與 nextSequence=1。新的連線不繼承舊 session；同一 connection 不可重新 handshake 來重設序號。重連需完整重新驗證。
6. 每個 session 限制一個 in-flight request，不做 pipeline 或自動 retry。重啟、斷線、中斷、版本更新、logout、console user 變更或 session expiry 必須廢止 session；sleep/wake 後舊 session 也失效，重新評估必要證據。

nonce 是 freshness / session-binding 參數，不是獨立登入憑證，不代替 OS authentication，也不抵抗已獲完全控制的可信 client。實際 API、熵、timeout、rate limit、session 容量及 expiry 數值留待安全審查與測試；不得從 fixture 的 256 entries 推算 production 限制。

### 8.3 欄位與所有權

| 欄位 | 產生者／權威 | 生命週期 |
|---|---|---|
| protocolVersion | 固定 protocol contract；雙端核對 | 不相容即拒絕；不降級 |
| requestID | Client，隨機 UUID | 一次新操作一個；Helper 持久化去重；不作身份證明 |
| sessionID | Helper CSPRNG | 綁定 connection；session 結束失效 |
| sessionNonce | Helper CSPRNG | 記憶體限定；Client 只回傳，Helper 比對；不跨連線 |
| clientSequence | Client 從 1 遞增 | Helper nextSequence 才是權威；不 wrap、不重設 |
| command / arguments | Client | 僅固定 typed command 與精確 schema；Helper 驗證範圍 |
| operationDigest | Helper 對嚴格解析後的 typed intent 重新計算 | 綁定協定版本、command、arguments、requestID、sessionID、sequence；不含 nonce；不是 MAC 或簽章 |
| daemonGeneration / authorizationEpoch | Helper | 非 caller-controlled；啟動、政策與身份變更時失效 |
| connection identity / console user / scope | OS evidence + Helper policy | 只用於 server-side 授權；不接受 payload 宣告 |
| hostBinding / capability evidence | Helper trusted observations | 不接受 caller 自報；變更後拒絕並 review |
| durable admission ordinal | 單一 Helper writer | 與 clientSequence 分離；跨 session 邏輯遞增，不是硬體計數器 |

候選 envelope：version、requestID、sessionID、nonce、sequence、command、typed arguments；不接受 arbitrary paths、shell、raw SMC、任意 preference key/value、caller authorization flags。digest 由 server 對 canonical typed encoding 計算；編碼格式與 test vectors 尚待 R03/implementation review。sequence 應以不經浮點轉換的有界整數表示，若 JSON 使用十進位字串則必須拒絕前導零、負號、空白、小數及溢位；最終 wire representation 尚未固定。拒絕未知欄位、重複 key、歧義數字、過大或過深 payload。不能對任意原始 JSON 計算 hash 就視為 canonical intent。

### 8.4 Request admission 與回覆

1. 在有界 transport input 上檢查已驗證 connection context，套用 per-connection 與 daemon-wide rate/capacity limits；再做嚴格 decoding。
2. 在單一序列化 coordinator 內重新核對 session ID、nonce、connection binding、daemon generation、authorization epoch、expiry、active console user 與版本政策。
3. 核對 command / arguments、權限、host binding、必要 capability、operator approval 與安全狀態。不得從 payload 提升 scope。
4. 檢查 requestID 是否已 durable admitted；檢查 clientSequence 是否等於 nextSequence。重複、低序號、高序號、零、溢位皆拒絕；拒絕不更新 sequence 或 durable state。未知結果的舊 operation 必須 review，不得用新 requestID 包裝成自動 retry。
5. 對可能造成 side effect 的命令，以單一 crash-consistent admission transaction 綁定 request ID、sequence、digest 與 durable prepared operation。未來若 ledger 與 journal 使用不同檔案，必須先證明兩者的 crash recovery invariant；不假設兩次 atomic rename 具備跨檔案 atomicity。
6. 確認 durable commit 後才消耗 sequence、進入唯一 executor；不確定時 fault latch，禁止再寫。不得單靠持有 NSLock 就釋放成不受控的並行 hardware work。執行前需再次確認授權/host/safety evidence，與 revocation 序列化；已開始的 side effect 不能假設可取消。
7. 保存 ACK、獨立 readback 與 outcome。Reply 應區分 admitted、denied、reviewRequired、verified outcome；admitted 不代表已完成硬體操作。Client 驗證 reply correlation（requestID、sessionID、sequence、version）後才呈現結果。
8. Timeout、transport interruption 或 reply 遺失皆視為結果不確定；關閉 session，重新驗證並透過獨立、授權的唯讀 recovery query 查詢既有交易，不重新執行。此 query 仍須具備自身 replay / authorization policy；其 schema 與結果保留期尚待審查。

Read-only status 和 mutation admission 分離設計；目前兩者均未開放 production。不得把高頻 status polling 塞進永久 256 筆 fixture ledger；production 的有界資料生命週期及安全清理政策須另行定義，不能以 FIFO 淘汰仍有效的 replay identity。任何未定義的清理、容量耗盡、sequence exhaustion 一律 fail closed。

### 8.5 R01 威脅模型

| 威脅 | 設計控制 | 剩餘限制 |
|---|---|---|
| 未授權程式或冒充 App/Helper | 雙向 OS signing enforcement | 實際 signed peer 驗證待真機 |
| 同一使用者下其他 process | connection binding、OS identity、nonce | 不以 UID/PID 單獨認證 |
| 已簽章但錯誤版本或撤銷 | server-owned version / revocation policy | 簽署與更新政策未定 |
| 舊 session / 重放 / sequence gap | per-session strict sequence + durable request ID | 不代表抗 checkpoint rollback |
| 多 App / 競爭 | single daemon owner、單一 coordinator、bounded in-flight | 跨程序 root ownership 未實作 |
| Crash / timeout / lost reply | durable prepare before dispatch、ACK/readback、reviewRequired | 不能承諾 exactly-once hardware effect |
| 文件竄改、連結、磁碟寫入不確定 | root-owned storage、固定路徑、OS lock、atomic commit、fail closed | fixture checksum 不提供 authenticity；root compromise 不在已完成的保護範圍 |
| 舊 checkpoint 還原 | fresh authenticated session、未確認舊狀態禁止 mutation | 本機檔案單獨不足以證明沒有惡意 rollback；需獨立證據或人工處置政策 |
| 可信 client 被完全控制 | 最小權限、typed commands、operator/safety gates | nonce 不能取代完整 client 安全；不得宣稱完全防護 |
| DoS / malformed input | bounded parsing、rate limit、session cap、拒絕重複請求 | 不保證可抵抗任意資源耗盡 |

### 8.6 測試與交接

R01 為文件設計，不新增 Swift API、wire format、entitlement、OS 操作或 dependency。CI 只證明現行程式回歸，不能證明候選協定安全或已實作。R02 補齊 session lifecycle、revocation / dispatch 競爭、跨檔案 commit 與 crash/recovery failure matrix；R03 補齊可測試驗收清單、canonical encoding test vectors 的要求、資源上限與未決簽署／發行／安裝決策。Implementation 另立任務且 production 全程 denied，直到經核准的實機驗收。


## 9. R02 — Session lifecycle、交易一致性與故障復原（候選設計）

### 9.1 狀態分離與單一權威

不得把 session ready、daemon healthy、operation verified 或實體控制已核准混為同一旗標。以下是未來設計狀態，非現有 Swift enum 或新增 IPC 功能。現行 productionScope 仍固定 denied。

| 狀態軸 | 候選狀態 | 權威 |
|---|---|---|
| Daemon | starting / recoveryRequired / ready / draining / faultLatched / stopped | 單一 coordinator，owner lock 及完整 recovery evidence |
| Session | unopened / active / inFlight / revoked / closed | server-side connection context、generation、epoch |
| Operation | absent / prepared / dispatchStarted / acknowledged / verified / abortedBeforeDispatch / reviewRequired | durable transaction record |
| Native restoration | notCaptured / captured / targetVerified / restorationPrepared / restoredVerified / reviewRequired | 原始 snapshot、獨立 readback 與 host binding |

Daemon ready 只表示內部狀態就緒，不授予任何 mutation。Operation verified 是某次操作在指定觀察時刻已確認的歷史結果，不等於目前硬體狀態或原始設定已復原。Fault 或 reviewRequired 不得被新 session、重連、計時器或重新建立 coordinator 清除。

### 9.2 Session 轉移與競爭規則

| 原狀態 | 事件／守門條件 | 次狀態／處置 |
|---|---|---|
| unopened | OS 雙向身分驗證、policy、active console、daemon ready、CSPRNG 成功 | active，nextSequence=1；未達條件則拒絕、關閉 |
| active | 正確 session/nonce/sequence、權限、容量及安全證據 | inFlight；僅保留一個請求 reservation |
| active | 無效 envelope、replay、gap、過期或不相容版本 | 拒絕，不消耗 sequence；過期、身份錯誤撤銷 |
| inFlight | 第二個 request | 拒絕；不可併行、不能更新 sequence |
| inFlight | 確定尚未 durable admitted 的拒絕 | active，sequence 不變；若結果不確定則撤銷並 review |
| inFlight | admission durable、結果已持久化且 transport 仍有效 | active，sequence 已消耗，下一筆需新 requestID |
| active / inFlight | logout、fast user switching、sleep/wake、斷線、中斷、更新、期限到、policy 變更 | revoked，拒絕所有新操作 |
| revoked | 任意請求、重複 handshake | 拒絕；只允許 close |
| revoked | connection 清理完成 | closed；新 connection 重新驗證 |

- 所有 admission、dispatch reservation、revocation、operation state transition 由同一 coordinator 序列化。使用 per-connection context 而非 caller payload；回呼須核對 generation、epoch 與 operation identity，不可讓過期 callback 推進新交易。
- Revocation 與 dispatch 的內部線性化點：只有在最後授權/host/thermal/console 檢查成功、仍持有有效 writer ownership 且 dispatchStarted 已 durable commit，才可在同一序列化邊界交付唯一 executor。若 revocation 先取得該邊界，則不交付；若 executor 已取得 reservation 並開始交付，後續撤銷不能宣稱可取消既有 OS side effect。OS 觀察與硬體呼叫之間仍可能改變，故這不是 OS 層原子授權保證；實機 API 必須另證明所需 precondition、取消能力及 readback。
- Executor 執行中不讓第二筆 mutation 進入；可用事件回傳 coordinator，不長時間持鎖等待 XPC reply 或硬體結果。遲到的 ACK 只能作為原 operation 的證據，無權重新 dispatch 或清除 fault；必要時人工 review。
- 同一 Session 內唯讀請求也核對 sequence，但不進永久 mutation ledger；read-only reservation 完成後更新 volatile sequence。重啟一律撤銷全部舊 session。唯讀路徑不得觸發恢復寫入或隱含 mutation。
- Sequence exhaustion 不 wrap；拒絕後關閉 session。任何操作 ID 已 admitted 即使未執行也不重用。Client 收不到回覆時不得推算 nextSequence；關閉後重新驗證並查詢既有 operation。
- 期限使用經驗證的 monotonic clock；若不能證明睡眠間的 elapsed time，sleep/wake 撤銷 session，不以 wall clock 或舊 process uptime 續期。時計回退、非有限值、overflow 或未知一律 fail closed。

### 9.3 持久化交易與 dispatch 順序

候選方案：一筆 mutation 的 replay admission、prepared journal 與 snapshot reference 必須在同一 crash-consistent durable transaction 中提交。不在本次選定 SQLite、單一 checkpoint 或其他儲存引擎。既有 fixture ledger 與 OperationJournal 獨立落盤，不具備此 production 原子性。

最少關聯欄位：schemaVersion、store identity、durable ordinal、operation/request identity、session identity、clientSequence、canonical intent digest、host/capability binding reference、snapshot identity 與完整性證據、operation phase、必要 ACK/readback evidence、fault/review reason。不得持久化 session nonce 或原始 IPC；診斷不輸出 UUID、nonce、PID、UID、raw preference 或完整簽章。實際原始 native snapshot 僅限安全復原必要的受保護 storage；不得以 hash 取代原始復原值。保留期限與清理須另審查。

| 步驟 | 必要證據／持久化 | 行為 |
|---|---|---|
| A: reserve | verified connection、session、strict sequence、policy、唯一 writer、safe original snapshot | 記憶體 reservation；尚未 dispatch |
| B: prepare | atomically commit admitted requestID + ordinal + prepared operation + snapshot reference | 成功後消耗 sequence；失敗或 uncertain 皆停止 |
| C: dispatch | 最後檢查授權 epoch、host binding、native state、conflict/thermal/sleep、executor ownership；durably record dispatchStarted | 同一 reservation 只能交付一次；禁止自動 retry |
| D: ACK | 回呼與 operation identity 相符，保存 ACK outcome | 不把 ACK 當成實體成功 |
| E: readback | 獨立、fresh、host-bound、與 operation 相符的原生 state／registration readback；持久化 verified 或 review | 只有 verified durable outcome 才可回報 verified |
| F: reply | 以 requestID/sessionID/sequence/version 綁定結果 | 回覆遺失不改變已保存 outcome；新連線只能查詢 |

只有 coordinator 能決定 phase；禁止從 caller 指定 operation state。Prepared 與 dispatchStarted 都不可在程序重啟後執行。若 pre-dispatch revocation 發生且仍在相同 owner/epoch、可證明尚未交付 executor，才可保存 abortedBeforeDispatch；此狀態仍消耗已 admitted ID。若無法證明則 reviewRequired。不可因原始值恰巧符合目標而推定交易從未執行。

### 9.4 Crash / failure matrix

| 中斷點 | 可確定事實 | 恢復規則 |
|---|---|---|
| reservation 前／後，未提交 B | 無 durable admission；client 未必知道 | 讀取並驗證全部 state；無不一致才可重新建立 session；禁止 client 自動重送 mutation |
| B commit 前／中，I/O failure | 是否落盤可能不確定 | fault latch；禁止 dispatch；重新開啟並核對完整 transaction，不刪檔重建 |
| B durable，尚未 C | prepared record 存在 | 重啟後 reviewRequired；不再 dispatch |
| C commit 前／中 | dispatch marker 可能不確定 | 不 dispatch；fault/review；保留 snapshot |
| C durable，executor 呼叫前／中 | 無法由 durable marker 證明呼叫是否發生 | reviewRequired，不重播 |
| executor 已呼叫，ACK 遺失／逾時 | side effect 可能已發生 | 保留 unresolved operation；獨立 readback 與人工 review |
| ACK durable，readback 前／逾時 | executor 回報不等於 outcome | reviewRequired；不自動重送或 restore |
| readback mismatch／不新鮮／host 不符 | outcome 無法確認 | reviewRequired；禁止覆蓋外部設定 |
| verified commit 前／中 | terminal outcome 尚未確定 | fault/review；不可回報 verified |
| verified durable，reply 遺失 | 歷史 verified outcome 可查 | 新 session 授權後唯讀查詢；不重播；目前 native state 仍需重讀 |
| restorePrepared／restore dispatch／restore ACK 後 crash | restore 可能未執行或部分執行 | reviewRequired；保留原始 snapshot；不自動重播 restore |
| owner lock busy、權限/owner/link/schema/checksum 錯誤、容量耗盡 | state 不可安全使用 | 不建立 mutation-ready daemon；不得以空 ledger fallback |
| checkpoint 缺失、跨檔案孤兒、ordinal/digest/snapshot mismatch | 交易不一致或歷史不完整 | quarantine/review，保留證據；缺檔不等於首次安裝 |
| host／OS／Helper 版本改變、舊備份還原 | 既有證據可能不再適用 | 不續用 session、不推定 ledger fresh；獨立驗證或人工處置 |
| storage fault 後新連線、其他 gate 或 process | 不可確認一致性 | shared owner-level fault latch；拒絕全部 mutation，不只故障 connection |

Storage uncertainty 即使當前檔案可讀也不能直接解除 latch。新 process 必須先取得唯一 owner、辨識已初始化 store 與缺檔、檢查 journal/snapshot/ledger 一致性、重新讀取 host/外部控制器並完成 review；不能把單一 checksum 當反回滾證據。若舊 checkpoint 完整但 stale 而無獨立 freshness source，本機資料不能證明未 rollback，production mutation 仍不得依賴此證明。真正全新初始化、migration、compaction、backup/restore、corruption recovery 的安全程序尚未定義。

### 9.5 Native setting 復原與唯讀查詢

- 復原是獨立的新操作，需重新授權、重新確認 host、原始 snapshot 完整、目前 native preference/registration 與最後 verified target 相符，以及無第三方控制器衝突；任何未知或外部變更都進 reviewRequired。原始 preference 不存在與存在某值必須區分。
- 不以 App 結束、daemon shutdown、logout、sleep 或 uninstall 保證 graceful restoration。先停止接受新 mutation，等待或記錄既有交易狀態；未復原時保留 journal/snapshot，顯示人工處理要求。不能為了 uninstall 清空紀錄或強制恢復舊設定。
- Recovery query 只向經新 session 授權、符合原 operation ownership policy 的 client 回覆最小化歷史狀態；不得接受任意檔案路徑或枚舉其他使用者紀錄，不以 requestID 單獨授權。unknown / notFound / expired / reviewRequired 不得解讀為未執行。查詢介面、跨使用者/管理員政策及資料保留期留待 R03。
- 只允許獨立唯讀 observation，不從 query 觸發補寫、重播、重置 ledger、解除 fault 或自動 restoration。

### 9.6 Fixture 既有程式差距（非本次程式變更）

本次以 R01 commit 對照 OperationJournal、NativeTargetRestorationSession、DurableRequestReplayLedger 與 RequestSecurityGate：
- 現有 journal 和 native restoration 已有 mock prepare/ACK/readback/review，不等於 production cross-store transaction。
- RequestSecurityGate 對 storageFailure 鎖存 replayLedgerFault，但 DurableRequestReplayLedger.admit 的 store.save 失敗沒有在 ledger owner 本身鎖存。若同一 ledger 被另一 gate 或直接 caller 再次使用，尤其 rename 已完成而 directory fsync 失敗的情形，舊記憶體 record 可能被重新寫回。這是靜態審查發現的 fixture 缺口；尚未以故障注入重現，不能宣稱 CI 已驗證 owner-level fail-closed。
- R02 不擅自更改既有 fixture API 或 production storage 架構。將 CG-P08-009-R07 列為已知缺口修正，須在下一個 production 實作前完成；優先於 R03 深入安全審查。驗收需模擬寫入失敗、同 ledger 再 admission（含其他 gate）、確認 sequence 不被使用、無 service dispatch，並測試重新開啟後的 checkpoint review 邊界。明確區分 pre-rename failure 與 post-rename uncertainty；後者需可控制故障注入才可宣稱驗證。
- 不宣稱現有測試做過真正 daemon kill/crash、root ownership、signed XPC、實機 readback 或 power loss。

### 9.7 交接與驗收

R02 文件驗收：五類狀態/權威分離（daemon、session、operation、restoration，以及獨立 physical authorization）、revocation 線性化邊界、B/C/D/E crash matrix、storage uncertain 與跨檔案一致性、recovery query 與復原限制均已定義。CI 只執行既有 regression，不能驗證未實作的狀態機。下一步先處理 CG-P08-009-R07 fixture owner storage fault latch；其後 CG-P08-010-R03 安全審查與未決決策。Storage engine、journal schema、正式 signing identity、retention/compaction、monotonic source 與真機控制仍未核准。


## R07 fixture 修正接續

CG-P08-009-R07 已提交 owner-level storage fault latch 與 pre-rename/controlled post-rename regression；待 CI 確認。此修訂不完成 production persistent fault/recovery、真實 fsync failure、power-loss 或跨檔案 transaction。R02 文件 CI #95 已成功；R03 仍待完成。
