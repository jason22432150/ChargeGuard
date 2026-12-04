# CG-P03-010 — P03 模擬基礎驗收
## 證據
CI #25 (47375548882) success，head 942abb2646e8e0fd3e7eb164156c38efa2266e69；192 XCTest 方法。P03-010 新增 5 regression 方法（總計 197），以本提交 CI success 為準，不提前宣告。CI 保留既有 build/unit/smoke/scenario，另獨立重跑 P03 safety acceptance regression。macos-15 runner，無安裝、root 或真實硬體寫入。
## 審查與補強
- runtime 每個 time-bearing entry 重新讀取現存 journal checkpoint 並比對 cache；external insert/delete/change/unsafe file -> revoke/review，維護及 acquire 不依賴舊 cache。依舊是 single instance/single writer 模型，不提供跨程序原子 filesystem lock；讀後到寫前仍可能有 race。
- maintenance 期間 service evidence expiry 或其他 runtime revoke 使 transaction 進 reviewRequired，不再留下可繼續的 pending phase；若 update 完成後新 observation 與 target manifest/registration 不符，保守鎖定。完成後持續約束預期安裝版本直到下次明確 maintenance；不是 signed package proof。
- BatterySnapshot 已將非有限、負值、超過 100 的 SOC 正規化為 nil；新增 recovery regression 確認不能解鎖。不是修復已證實的 SOC 漏洞。PrivateFileStorage read loop 使用 caller 的 maximumBytes 而非 SettingsSchema 固定上限。
## 驗收矩陣
| 任務 | 軟體證據 | 未完成 |
|---|---|---|
| 001 | IPCContractTests | production typed reply/identity |
| 002 | XPCTransportTests | 跨程序命名 service |
| 003 | PeerSecurityTests | OS enforced signing, console auth, durable replay |
| 004 | HelperLifecycleTests | 實際 SMAppService registration, live health |
| 005 | SettingsStoreTests | protected ancestors/ACL, single writer lock, repair |
| 006 | OperationJournalTests | authenticated readback, durable fault/restore, power loss |
| 007 | ControlSessionTests | OS console/session events, trusted ownership binding |
| 008 | MaintenanceCoordinatorTests | signed install/update/uninstall, persistent maintenance |
| 009 | HelperRuntimeTests | hardware executor, cancellation, runtime IPC |
| 010 | regression CI + this report | 實機與正式 Helper 尚未驗收 |
## P04 gate
P03 僅 mock-only foundation。P04 可先研究並實作 read-only capability/evidence inventory、platform split、mock backend/contract；不得因 CI success 啟用真實寫入。真機操作前必須逐機型建立可追溯硬體讀回/控制語義、可信 restore 原生系統管理、人工授權、OS-enforced peer identity、受保護 single writer storage、異常恢復及衝突處置；先驗證安全釋放再嘗試寫入，不能靠移除檔案/清除 journal 達成。缺少證據、不同機型、未知硬體或其他工具衝突一律不支援。不得要求停用 SIP/FileVault，不做未知鍵寫入試探，不繞過韌體保護。SMAppService 實際註冊、正式簽章、Team ID、bundle packaging 與可信 IPC 待具備條件再完成。P04/P07 必須補驗，不能以 P03 完成率表示可發行產品。
## 剩餘高風險事項
- No real hardware safe-state proof: even verified journal may indicate active control; restart requires review, no automated repair/unlock.
- No authenticated production daemon; PID/EUID test isolation only. Same UID adversary and cross-process race not covered.
- Maintenance transaction not persisted; restart may lose in-memory transaction, no actual OS mutation currently.
- Pending operation thermal/sleep interruption locks rather than verified safe physical restoration; no automatic retry in integrated runtime. No real console/service scheduler. 
- Settings backup dual-file non-transactional, no power loss proof; unknown version/unsafe files fail closed. Journal checksum unkeyed, not tamper-resistant.
- User-facing app, actual control, Intel/Apple Silicon matrix and macOS 13/15/26/27 physical coverage remain open.
