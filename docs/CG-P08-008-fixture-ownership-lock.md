# CG-P08-008 — Fixture Session OS Advisory Ownership Lock

日期：2026-12-06。前置任務 CG-P08-007；基準 Commit `c454e12893c63eb97e8e232fc2eddf3421a55716`；CI #84 成功。

## 1. 目標

為 `NativeTargetRestorationSession` 增加 kernel-managed advisory exclusive lock，避免兩個遵循同一協定的 ChargeGuard fixture session 同時持有相同資料目錄。鎖定必須在載入 checkpoint 前取得，並持有至 session 物件終止。

本任務只保護 development/mock session，不建立 production Helper，不使用 root 權限，不建立 XPC/Mach service，不連接 PowerUIAgent，也不開放真機控制。

## 2. Lock contract

- 固定檔名：`.native-target-session.lock`，不可由呼叫端指定。
- 先以 `O_NOFOLLOW` 開啟並驗證既有 0700、current-UID 私有目錄。
- lock file 必須是 current-UID 擁有的 regular file，權限 0600，link count 必須為 1。
- 不接受 symlink、hardlink、錯誤 owner、錯誤 mode 或非 regular file。
- 使用 `flock(LOCK_EX | LOCK_NB)` 非阻塞取得 exclusive lock。
- 取得失敗且原因是 lock busy 時回報 `ownerBusy`；其他檔案或系統錯誤 fail closed。
- lock descriptor 由 session 持有；session 終止或程序退出時由 kernel 釋放。
- lock file 本身保留在資料目錄，不因 session 結束而刪除，避免 unlink/recreate 造成鎖定 inode 分裂。

## 3. 與既有 ownership 的關係

- `ownerSessionID`：持久化交易歸屬資訊，供 checkpoint 對照與診斷。
- `fixtureAdvisoryLockHeld`：表示目前 session 已持有 fixture advisory lock。
- `crossProcessOwnershipEnforced=false`：不將 fixture lock 誤稱為 production ownership/security boundary。
- `productionAdapterAvailable=false`、`physicalMachineVerified=false`、`executionAuthorized=false` 維持 false。
- Lock 只協調使用相同固定 lock file 並遵守協定的 session；advisory lock 不是對抗同 UID 惡意程序的安全邊界。
- 直接使用舊的 fixture-only `NativeRestorationCoordinator` 不會自動取得此 session lock；整合操作入口必須使用 `NativeTargetRestorationSession`。

## 4. 測試與 CI

新增/擴充測試：

1. 第一個 session 成功取得 lock。
2. 同一資料目錄的第二個 session 立即得到 `ownerBusy`，不等待、不修改 checkpoint。
3. 第一個 session 終止後，後續 session 可以取得 lock。
4. lock file owner、0600 mode、regular-file type 及 link count 驗證。
5. symlink lock file 拒絕。
6. hardlink lock file 拒絕。
7. 啟動獨立 OS process，嘗試取得同一 lock file；確認非阻塞 exclusive lock 被拒絕，證明 cooperating process 間的核心鎖定有效。

CI 在 macOS 15 runner 執行完整 Unit tests 與 P08 fixture ownership lock regression。跨程序測試透過 CI 已使用的 Python 3 標準函式庫 `fcntl.flock` 啟動子程序，僅驗證同一 lock file 的 OS advisory lock；不新增產品執行相依套件。測試不安裝 Helper、不要求管理員權限、不修改系統設定。

## 5. 已知限制

- `flock` 是 advisory lock；不遵循協定的程序仍可忽略它。
- current-UID 可存取資料目錄的程序仍可能刪除或替換 lock file；production 必須改用 root-owned private state directory。
- 本任務未實作 authenticated XPC peer、server-issued session nonce、durable replay ledger、root-owned directory、launchd single daemon 或正式 Helper lifecycle。
- 沒有將 lock 結果當成 hardware monotonic evidence，也不代表跨重啟 operation 可以 replay。

## 6. 驗收結論

CG-P08-008 僅完成 fixture session 的 OS advisory exclusive lock 與檔案安全檢查。它降低意外的多 session 競爭風險，但不解除 production XPC、Helper、firmware、實機驗收及 physical-control gates。


## CI 驗收紀錄

- CI #87｜Run ID `47615766936`｜Attempt 1｜成功
- Commit：`571b4850150e9cf941431a4360e63d3cf5ddc8b7`
- 驗收包含獨立 OS Process 對同一 lock file 的非阻塞 exclusive lock 測試。
