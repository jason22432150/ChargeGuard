# CG-P08-010 — Production Authenticated Session & Replay Protocol Design

日期：2026-12-06。
狀態：R01 協定與威脅模型設計通過 CI #94（Run ID `47621509238` / Attempt 1 / Success，Commit `de5e98758261b9aaf8849db4cb0990189f770b27`）；R02 狀態轉移與故障矩陣通過 CI #95（Run ID `47630082084` / Attempt 1 / Success，Commit `29391601f2f1907ff4cc2d06b1d8bad1da216c0f`）；R03 安全審查與實作驗收規格通過 CI #97（Run ID `47631811797` / Attempt 1 / Success，Commit `e5f924e49999bd9347ca2ac7de673db3a528590f`）；P08-009-R07 已通過 CI #96（Run ID `47630732249`，Attempt 1，Success）。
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

CG-P08-009-R07 owner-level storage fault latch 與 pre-rename/controlled post-rename regression 已通過 CI #96；516 XCTest methods 零失敗，三個新增 regression 均成功。此修訂不完成 production persistent fault/recovery、真實 fsync failure、power-loss 或跨檔案 transaction。R02 文件 CI #95 已成功；以下 R03 為設計審查，不代表 production 實作已核准。


## 10. R03 — 安全審查、驗收規格與未決決策

### 10.1 審查基準與結論

基準 commit `bc0db5ee117394bfd69f37284c80be6e6d6f4b59`、CI #96 / Run ID `47630732249` / Attempt 1 / Success；57 steps success、516 XCTest methods、0 failures。實際 log 確認 testOwnerLatchesActualRenameFailureAcrossGatesAndDirectAdmission、testUncertainCommitAfterRenameCannotBeOverwrittenByFaultedOwner、testUnsupportedSchemaAndOversizedCheckpointFailClosed 通過。Fixture owner-level latch 缺口已修正，並非持久化 production fault recovery。未執行真正 fsync syscall failure、power loss 或 daemon crash。

對照 R01/R02、P08-004、P07-007、P07-008：候選協定有明確 fail-closed 邊界，可進入**離線、純資料、mock-only**實作準備；不能核准 production listener、root Helper 或 native mutation。此為專案內部設計 review，不是獨立資安稽核、正式簽章驗證或 Apple 審核。

### 10.2 候選 wire contract 與 canonical vectors

既有 IPC v1 保持完全相容；新 v2 namespace/codec 必須隔離，不能由舊 endpoint 協商升權。以下為待離線 prototype 驗證的候選格式，正式 wire schema 需另 review。

- Envelope 固定欄位：version（整數 2）、requestID、sessionID（canonical lowercase hyphenated UUID）、nonce（32 bytes 的固定 64 個 lowercase hex 字元）、sequence（UInt64 canonical decimal string，1...UInt64.max）、command（固定 enum）、arguments（command-specific closed schema）。握手與 response 使用各自 schema，不允許多餘欄位、null 代替 absent、duplicate keys、非 UTF-8、trailing data、非法 escape 或超限 nesting。需在數值轉換之前檢查語法與長度；不能依賴 JSONSerialization 對重複 key 或 NSNumber 的隱含轉型。
- nonce 不寫入 durable record 或 diagnostics；比較不能以 timing-safe 宣稱取代測試；使用經審查的固定長度比較。OS connection context 不能序列化成可由 client 自造的認證物件。
- 由 server 先產生 typed intent，確定每個 command 的允許欄位及取值，再 canonicalize。候選 digest 使用 SHA-256 與獨立 domain tag `ChargeGuard/operation/v2`；綁定 version、requestID、sessionID、sequence、command、arguments；不含 nonce。建議固定欄位順序、固定寬度整數 big-endian、UUID 16 bytes、變長欄位 length-prefix、enum 固定 wire tag，避免 JSON key order、Unicode normalization、浮點或平台 locale 造成歧義。這不是 MAC、簽章或 anti-rollback proof。最終二進位 tag/argument encoding 表與 golden hash vectors 必須先固定，不能在文件階段假裝已驗證。
- 離線 prototype 先只支援 synthetic status、mock operation 與 recovery lookup；不新增真實 mutation command，不能把 fixture success 轉成 physical authorization。

| Vector ID | 輸入與預期 |
|---|---|
| V01 | sequence "1"、"18446744073709551615" 精確解析；後者為終止序號，不 wrap |
| V02 | "0"、"01"、"+1"、"-1"、"1.0"、"1e0"、" 1"、"18446744073709551616"、JSON number/boolean 皆拒絕 |
| V03 | 正確 64 hex nonce；少/多一字元、uppercase、非 hex、未知 session 皆拒絕 |
| V04 | canonical UUID 正確；錯長度、無 hyphen、uppercase、非 hex 皆拒絕，不允許異形別名 |
| V05 | duplicate/unknown key、nested duplicate、invalid UTF-8、trailing data、invalid escape、過大/過深 payload 皆拒絕 |
| V06 | 合法 key order/whitespace 變化解析成相同 typed intent 時，canonical bytes/digest 必須相同 |
| V07 | 逐一改變 requestID/sessionID/sequence/command/合法 argument，digest 必須改變；nonce 改變不影響 digest，但 session admission 必須拒絕錯 nonce |
| V08 | 固定 golden bytes 與 SHA-256 expected hex 由獨立實作產生並提交；macOS arm64/x86_64 結果須一致；實際 hash 待實作驗證 |
| V09 | v1 request 無法進入 v2 admission；v2 不能透過 v1 legacy decoder 誤接受 |
| V10 | response correlation mismatch、oversized reply、wrong version 或 unknown result 不顯示成功 |

### 10.3 初始資源上限（離線 prototype 測試候選值）

下列是可調的初始保守測試值，不是正式性能承諾，未經真機量測；不改現行 IPC v1 常數，不引入 production runtime 或 scheduler。所有界線須測試恰好 N 與 N+1、負值、溢位、超時、併發和 memory cleanup。

| 資源 | 初始候選 | 行為 |
|---|---|---|
| v2 request / response bytes | 4 KiB / 256 KiB | 超限拒絕；傳輸層限制也須另驗證，不能僅在解碼後限制 |
| JSON depth / field count | 4 / 32（全樹總欄位） | 先有界解析；未知欄位拒絕 |
| connection/session | daemon 最多 8 connection，最多 4 active session | 不搶占現有 session；每 connection 只開一個 |
| request concurrency | 每 session 1；daemon mutation 1 | 不排無界佇列；busy 拒絕 |
| rate limit | 每 connection 16 / 10 秒；daemon 64 / 10 秒 | 含錯誤請求；拒絕不得重置計數 |
| idle / absolute session life | 60 秒 / 15 分鐘 | monotonic clock；idle 以成功 admission 更新，不能突破 absolute life；sleep/wake 撤銷 |
| handshake / transport reply wait | 5 秒 / 5 秒 | transport timeout 不等於 executor deadline 或 rollback；未知結果走 review |
| diagnostic event buffer | 64 條 bounded event | 不含 nonce、UUID、raw IPC、UID/PID 或偏好值 |
| fixture durable replay entries | 維持 256，256 KiB | 不 FIFO 淘汰；不外推為 production retention |

正式 mutation ledger retention 必須根據實際操作頻率、容量與安全清理方案設計。不能按日期自動移除仍可被重用的 ID；未定義 safe compaction 前，容量不足拒絕 mutation。高頻唯讀狀態使用獨立 session sequence/有界 volatile cache，不消耗永久 mutation storage。若需區分 read-only requestID 與 durable mutation ID，採 closed command category 與 server-side validation，不能由 caller 自報 scope。

### 10.4 Recovery-only 邊界與審查缺口

R01 的 session 建立要求 daemon ready，但 R02 要求在 recoveryRequired/fault 下能查詢歷史紀錄。為避免復原查詢死結，候選設計增加獨立 recovery-only authorization：先完成同等 OS 雙向認證、console/ownership policy、fresh session、strict sequence，僅允許 bounded query；不得進入 mutation-ready、不得重設 fault、不得把 query 結果轉成恢復指令。若 store 本身不可信或不可讀，只回覆粗粒度 unavailable/reviewRequired，不枚舉原始紀錄。原交易與授權主體的持久關聯仍需 owner policy 決定；不把 UUID 當 authorization。正式的 recovery-only scope 尚未實作，PeerAuthorization.productionScope() 仍 denied。

ReviewRequired/verified 均為歷史交易結果；未解決 journal 不得因任何新 session 成功握手而解除。若 revocation 在 dispatch 之後發生，已有 side effect 的證據仍需安全保存；不得以 epoch 不符為由丟失原交易證據或允許下一筆操作。這個 callback 路徑必須由測試證明只更新原交易，無法 dispatch 新交易。

### 10.5 實作驗收矩陣（全部為未實作的 production 驗收）

| Gate | 驗收與必要證據 | 驗收環境 |
|---|---|---|
| S01 | v2 codec：V01–V10、fuzz/negative input、bounded parse；v1 regression 不變 | 離線 CI |
| S02 | mock session：CSPRNG failure/collision、nonce/session/connection mismatch、strict sequence、過期、capacity、rate、restart；production denied | 離線 CI |
| S03 | mock coordinator：two clients/race、one in-flight、revocation vs dispatch 的兩種事件次序、late ACK、clock/sleep faults；以 executor spy 計數，rejected=0 dispatch | 離線 CI |
| S04 | mock durable transaction：B/C/D/E 各 crash cut、pre/post-rename error、orphan/mismatch、missing initialized store、corruption、capacity、schema；重開不重播、保留 snapshot、故障 latch | 離線 CI + 受控 subprocess crash |
| S05 | mock recovery-only query：錯誤 owner、unknown/expired、faulted store、lost reply；確認無 mutation、無 raw identifiers、不可 clear fault | 離線 CI |
| S06 | 選定 store 後驗證跨紀錄原子性、fsync 語意、migration/backup/compaction、root-private ownership、ACL/ancestor checks、缺檔辨識及 rollback policy | 獨立儲存 review；經核准實機 |
| S07 | 真正雙向 signed XPC：正確與錯誤 Team/ID、錯簽章/未簽章、revoked/unapproved version、PID/EUID mismatch；禁止 v1 fallback；macOS 最低版本及兩架構 | 有核准身分的簽署測試環境 |
| S08 | daemon lifecycle：SMAppService 實際 approval/register/revoke/uninstall、unique owner、logout/fast user switching、sleep/wake、upgrade/downgrade，無意外 root 或 system preference 修改 | 經核准隔離 Mac |
| S09 | exact model/OS/build/firmware、已審查 native interface、original capture、conflict detection、bounded control、independent readback、復原、實機故障演練；每個能力獨立驗收 | 經使用者同意的實體 Mac，非 VM |
| S10 | signed release、Hardened Runtime、最少 entitlements、notarization/Gatekeeper（按核准發行管道）、安裝升級移除及安全文件 | 核准的 release candidate |

每 Gate 必須引用對應 commit、測試報告及環境，失敗、跳過、未知皆未通過；CI 成功不能覆蓋 S06–S10 的實機與人工核准。既有 P07-008 九項 physical-control gate 與 P07-007 release blockers 仍全部獨立有效。S01–S05 可以使用 synthetic evidence，但不得提供將 synthetic evidence 轉為 production authority 的 API。

### 10.6 未決決策（不在本次自行選定）

| 決策 | 必要條件 | 阻擋 |
|---|---|---|
| D01 發行管道、授權、Team ID、App/Helper bundle IDs | owner 核准、實際簽章來源 | S07/S08/S10 |
| D02 LaunchDaemon label、安裝/升級/移除、root state path | owner 核准，ServiceManagement 與 least privilege 審查 | S06/S08 |
| D03 production storage engine/transaction schema | 比較單一原子 checkpoint 與 transactional store 的容量/一致性/維護成本；不因設計文件引入 SQLite | S04/S06 正式版 |
| D04 跨使用者、管理員、recovery owner policy | 明確可讀範圍、隱私、稽核及人工復原程序 | S05/S08 正式版 |
| D05 retention/compaction、initialization/migration、backup/restore、rollback threat boundary | 有界儲存與可信 freshness 策略；若需獨立 monotonic source/witness 另提案，不假設 TPM 或 Pi | S06 |
| D06 native capability 與實機測試授權 | 指定 exact Mac/OS/build/firmware、已審查 API 與恢復策略，使用者明確核准 | S09 |
| D07 正式資源上限與 wire encoding | 離線 golden vectors、arm64/x86_64 與壓力測試 | S01–S05 正式版 |

不要求使用者提供憑證、私鑰或密碼到聊天或 repository。尚無正式授權時只能進行離線 mock prototype；不可擅自選定以上架構或擴大安全範圍。

### 10.7 下一任務（候選交接，不是 production 授權）

CG-P08-011 — Offline Session Protocol Prototype。按既有 SwiftPM 架構，先新增獨立純資料 v2 envelope codec 與 golden/negative vectors，保持 v1 decoder、現有 app/CLI、anonymous XPC 及所有 production flags 不變；不接實體 transport，不要求 root，不新增第三方 dependency。R01 實作僅覆蓋 S01 的離線部分，後續再分離 mock session/coordinator 與 transaction 測試；若需重大架構或 wire contract 變更先取得同意。P08-010 本身只完成設計文件的三項驗收，R03 CI 尚待確認，不能標為 production security verified。


## R03 設計結案

CI #97 / Run ID `47631811797` / Attempt 1 / Success；57 steps success。P08-010 三項設計文件已驗收，不代表 S01–S10 正式安全 gate 已通過。接續 [CG-P08-011](CG-P08-011-offline-session-prototype.md) 離線原型。
