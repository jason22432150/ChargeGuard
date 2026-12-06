# CG-P08-010 — Production Authenticated Session & Replay Protocol Design

日期：2026-12-06。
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
- 不假設沒有 TPM 的主機能提供 HardwareMonotonic；未來若需抗 rollback，另定義 A/B witness 或其他受信任 monotonic source 的 threat boundary。
- `productionScope()` 與所有 physical execution flags 維持 denied/false。
- 完成文件與 review checklist 後，才可另開 implementation task；Team ID、Bundle ID、簽署與安裝決策須先取得專案擁有者核准。

## 7. 子任務

- CG-P08-010-R01：協定與威脅模型設計。
- CG-P08-010-R02：狀態轉移與 crash/failure matrix。
- CG-P08-010-R03：安全審查清單與未決決策整理。
- 本任務不包含 Production XPC implementation。
