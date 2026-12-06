# CG-P08-011 — Offline Session Protocol Prototype
日期：2026-12-06。前置 P08-010-R03，Commit `e5f924e49999bd9347ca2ac7de673db3a528590f`，CI #97 / Run ID `47631811797` / Attempt 1 / Success。R01 實作提交待 CI。

## 範圍與子任務
- R01：獨立 v2 request/reply codec、closed grammar、canonical typed intent、golden/negative vectors、v1 isolation（本次）。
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
