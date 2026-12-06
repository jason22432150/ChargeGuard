# CG-P08-011 — Offline Session Protocol Prototype
日期：2026-12-06。前置 P08-010-R03，Commit `e5f924e49999bd9347ca2ac7de673db3a528590f`，CI #97 / Run ID `47631811797` / Attempt 1 / Success。R01 通過 CI #98（Run ID `47632658920` / Attempt 1 / Success，Commit `b380c082f1ba430e1d95fe05822622cec6e64f04`）；58 steps success，526 XCTest methods、0 failures。R02 實作提交待 CI。

## 範圍與子任務
- R01：獨立 v2 request/reply codec、closed grammar、canonical typed intent、golden/negative vectors、v1 isolation（CI #98 通過）。
- R02：mock session admission、fresh nonce/connection binding、sequence exhaustion、expiry/rate/capacity（S02）。
- R03：mock single-writer coordinator、revocation race、executor spy（S03）。
- R04：offline durable transaction / crash cuts（S04），不選定 production store。
- R05：offline recovery lookup 與整合驗收（S05）。
上述為五項離線原型任務；若失敗需沿用目前任務並增加 revision，後續編號以實際進度更新。S06–S10 仍不在本任務。Production 全部 denied，沒有 XPC listener、root Helper、SMAppService、native writes 或新 dependency。

## R01 候選 wire contract
獨立 OfflineIPCCodec，維持 IPC v1、App/CLI、anonymous XPC 不變。request 精確七欄：version=數值 token 2、canonical lowercase UUID requestID/sessionID、64 lowercase hex nonce、UInt64 canonical decimal string sequence (1...max)、command、arguments object。指令 syntheticStatus/{}、mockOperation/{scenario: 既有 IPCScenario}、recoveryLookup/{operationID: canonical UUID}。不接受其他命令或任意路徑/硬體參數。Reply 精確五欄：version、requestID、sessionID、sequence、result；解碼必須提供原 request，核對三識別欄位與 command-specific result。所有結果 synthetic，不表示物理操作成功。Nonce 格式檢查不等於 session 驗證；handshake、實際 session/nonce/sequence admission 交 R02。沒有 transport adapter。

採用獨立狹義 JSON grammar（objects、strings、exact token 2），限制 bytes（4096 / 262144）、depth 4、總 fields 32；用 Foundation JSONDecoder 驗證每個字串 token，檢查 decoded duplicate keys，再驗證精確 schema。允許合法 whitespace/key order/string escapes 的同一語義；不允許 arrays、bool、null、任意 number、2.0、2e0、非法 escape/trailing data 或未知欄位。只新增候選 codec，不改共享 StrictJSON。此窄 grammar 是離線實作決策，尚非正式 wire contract。

## Canonical intent / SHA-256
ASCII domain ChargeGuard/operation/v2 + NUL + UInt16 BE 2 + request UUID 16 bytes + session UUID 16 bytes + UInt64 BE sequence + fixed command tag + typed argument bytes。tag 01 syntheticStatus、02 mockOperation（scenario tag 01 hysteresis、02 dischargeRecovery、03 thermalConflict、04 recoveryTimeout、05 sleepWake、06 thermalEscalation）、03 recoveryLookup（operation UUID 16 bytes）。所有欄位固定長度，沒有變長 argument；若未來增加變長欄位需明確 length-prefix 及 review。nonce 不進 digest；digest 不是 MAC/簽章/anti-rollback proof。所有編碼仍是 candidate，不是正式 protocol。

三組 golden bytes/hash 已用獨立 Python 計算（uuid.UUID.bytes、struct.pack big-endian、hashlib.sha256），固定 request 11111111-1111-4111-8111-111111111111，session 22222222-2222-4222-8222-222222222222，sequence 1，lookup operation 33333333-3333-4333-8333-333333333333：
- status: 2b937e376ac6e72f78813f53a9b2c3ebbcb8cf27421f2c610f4a662b9d0c468f
- mock hysteresis: 17328c2579e41e7f5d0e9dc9d073768d914d2924a2d2e48b12f6b4d2b0c33275
- lookup: 86ac52464d92975df78901f8426b55edee25e551be105677f9dc13e30e71ed95

## 驗收
OfflineIPCCodecTests 包含 10 test methods，涵蓋 V01–V10 codec 部分：all typed commands、sequence 1/max、invalid syntax/overflow、UUID/nonce grammar、duplicate/unknown fields、depth/field/byte limits、golden digests、intent change/nonce exclusion、v1/v2 separation、reply correlation 與 result constraints。新增獨立 CI step 同時執行 OfflineIPCCodecTests 與 IPCContractTests，保留全套 CI。尚未執行真正 session binding/unknown session rejection、nonce 比對、sequence consumption/exhaustion、handshake、fuzz campaign、兩種 macOS 架構、transport-level size protection 或 production authorization。須在後續任務驗收；CI 通過不能宣稱完整 S01 或正式協定已完成。


## R02 — Offline Session Manager（fixture-only）

新增 HelperCore internal-only manager 與 server-created connection object identity。不得由 wire payload 指定 scope、connection identity 或驗證旗標。fixture harness 明確 simulation opt-in、提供 synthetic scope 與 monotonic time；正常 entropy 路徑以 Security.framework SecRandomCopyBytes 取得 48 bytes，前 16 形成 UUID v4、後 32 形成 nonce。亂數錯誤、長度錯誤、ID 或 nonce collision 拒絕。測試 seam internal，不提供 production authentication。

- 一條 connection 一次成功或開始亂數生成的 handshake；版本不符、容量不足可在同 connection 重試，但必須計入 rate budget。撤銷後不可重新 handshake；close 移除 connection。活躍上限 8 connection / 4 session。
- 全部狀態在同一 NSLock 序列化；reserve 前檢查時鐘、過期、global/per-connection rate、v2 codec、connection/session/nonce、scope、in-flight、requestID/sequence 與容量。未知或錯誤 session / nonce 撤銷該 session。Nonce 固定長度 XOR 累積比較，不宣稱 compiler constant-time guarantee。
- statusOnly / simulation / recoveryOnly 是 synthetic scope；recoveryOnly 只允許 recoveryLookup，不是 production recovery 授權。reserve 不 dispatch、不消耗序號；finish 必須使用相同 reservation object。admitted=true 僅代表 fixture volatile admission，消耗 sequence、保存該 session 的 requestID、更新 idle；admitted=false 表示已知沒有 admission，釋放 reservation。未來 coordinator 必須證明 durable prepare、dispatch 與 abort semantics，不能直接用這個 bool 當 production evidence。
- 序號不 wrap，UInt64.max completion 關閉 session；目前測試 pure sequence boundary helper，而非從 1 執行至 max。拒絕重複 ID、gap、舊序號及 concurrent pending；volatile request ID 集合 per session 上限 2048，不 eviction。這是保守 fixture 候選值，非 production retention；跨 session durable ID 防重放留待 R04。
- 每 connection 16/10s、global 64/10s；已註冊 connection 的 handshake/請求（含 malformed、拒絕）先算 global budget，再檢查 per-connection budget。未註冊 handle 不進 parser。register/close 是 fixture lifecycle API，非 IPC request。global history 不因 connection close 清除。
- idle 60s、absolute 900s，以 fixture 傳入 monotonic time；expiry 在下一次 time-bearing API 檢查，無背景 timer。時鐘回退、NaN、negative 或 infinity latch 並清除全部 connections；revokeAll 代表 logout、sleep/wake、policy/update 等 fixture event，清除 sessions/pending，仍禁止舊 handle 再開 session。沒有 OS 事件整合。
- 為有界 collision history，新 owner lifetime 最多 256 issued sessions，保留 ID/nonce 於記憶體，容量滿拒絕，不淘汰。Nonce 不在 log、diagnostic 或 disk；此設計僅供 fixture，正式安全清理/retention 未選定。新 manager 重新使用系統 entropy，沒有持久化 session generation、anti-rollback 或真正 daemon restart 證明。
- 新增 10 XCTest methods：explicit opt-in、system entropy、failure/collision、sequence/replay/busy/abort/stale reservation、cross-connection/nonce、scope、idle/absolute、capacity、malformed/global rate、revoke/clock fault、issued cap/fresh manager。專用 CI step 及全套 CI 待執行。
- R01 526 XCTest methods 與 3 golden vectors 均通過 CI #98。R02 仍未實作 transport handshake codec、實際簽章、global mutation single-writer、executor spy、durable admission、持久化 fault review、真機或 fuzz campaign。下一步 R03 mock coordinator；不得開放 production。
