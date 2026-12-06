# CG-P08-011 — Integration Security Review & Close-out

日期：2026-12-06
任務：CG-P08-011-R08
基準 Commit：`0eb33486d5297c4e9402345e0d3b1d8a175b6083`
基準 CI：#104 / Run ID `47642783385` / Attempt 1 / Success
CI Workflow：`CG-P01 macOS read-only CI`
結果：62 steps success；566 XCTest methods、0 failures。

## 1. 結論

**P08-011 離線候選原型可結案。Production readiness 不通過，也未被本任務評估為可通過。**

五個離線範圍已分別通過 CI：

| 範圍 | 驗證 CI | 結果 |
|---|---:|---|
| R01 IPC v2 codec / closed grammar | #98 | 成功 |
| R02 Session Manager | #99 | 成功 |
| R03 Single Writer Coordinator | #100 | 成功 |
| R04–R06 Durable transaction / crash / capacity / semantic validation | #102、#103 | 成功 |
| R07 Recovery-only query | #104 | 成功 |
| R08 Integration security review | 本次文件審查 | 完成 |

CI #101 曾因 fixture monotonic clock 測試錯誤失敗；R05 修正後由 CI #102 成功驗證。不可將 #101 隱去，也不可將它視為目前未解決的程式失敗。

## 2. 實際架構邊界

### 已存在
- IPC v1：目前 HelperService / anonymous same-process XPC 使用的現行 contract。
- Offline IPC v2：獨立 typed codec、nonce/session/sequence fixture manager、single-writer coordinator、durable mock transaction、recovery-only query。
- Durable fixture：明確 provision/reopen、current-UID 私有檔案、advisory lock、atomic checkpoint、SHA-256 consistency check。
- Test-only XPC：anonymous listener，same-process PID/EUID gate、每 connection 一次 request；不是正式 peer authentication。
- Production authorization：`PeerAuthorization.productionScope()` 固定 denied；硬體控制與 execution flags 維持 false。

### 尚未存在
- IPC v2 到 XPC 的 production transport adapter。
- 已驗證 App/Helper code-signing requirement 的 OS peer identity。
- Trusted console-user identity provider、authorization epoch、daemon generation 的 production binding。
- 正式 LaunchDaemon / SMAppService 註冊、root Helper、安裝/卸載/更新流程。
- Root-owned production journal、獨立 freshness/anti-rollback witness。
- 實際電池/SMC 寫入、充電上限調整及真實 readback。

## 3. 安全性審查結果

| 控制項 | 離線 fixture 結果 | Production 判定 |
|---|---|---|
| Closed typed command set | 已驗證 | 仍需正式 schema review |
| Request ID / sequence replay | 已驗證 | 尚無跨重啟 production authority |
| Nonce / connection binding | 已驗證 | 不等於 OS peer authentication |
| Single writer | 同程序 coordinator lock | 尚無跨程序 daemon ownership |
| Durable prepare-before-dispatch | mock checkpoint | 非 production journal |
| SIGKILL recovery | 四個 durable cut 通過 | 不等於 power-loss proof |
| 256-entry capacity | fixture 邊界通過 | 不代表 production quota |
| Checksum / semantic validation | fixture 測試通過 | 無 MAC/signature/anti-rollback |
| Recovery-only query | owner object + scope 隔離 | owner 不是 OS principal |
| Hardware authorization | 固定 false | 保持 denied |

## 4. 具體限制與風險

### 4.1 身分與簽章
`SigningIdentity` 只建立候選 requirement 字串，沒有透過 Security.framework / XPC 實際驗證對端簽章。App Info.plist 的 `org.chargeguard.development` 是開發識別，不可作為 production identity。Team ID、Bundle ID、designated requirement、更新/撤銷策略均未核准。

### 4.2 服務部署與權限
`ServiceManagementAdapter` 只讀取 `SMAppService` 狀態，不註冊或解除註冊服務。Repository 沒有正式 LaunchDaemon/LaunchAgent plist、entitlements、簽署與安裝流程。LaunchDaemon vs SMAppService、root vs user agent 尚未決策。

### 4.3 儲存與回滾
Fixture 的 SHA-256 checksum 只偵測資料損毀/不一致，不提供來源認證或防回滾。Advisory lock 與 current-UID private directory 不防同 UID 惡意對手。正式 root-owned state、atomic durability policy、backup/restore、獨立 freshness witness 均未設計完成。

### 4.4 Crash / power-loss
SIGKILL 測試是在 Prepared、Dispatched、Acknowledged、Verified checkpoint 已完成後終止 child。沒有覆蓋任意 write/fsync/rename 中斷、突然斷電、實體磁碟故障、APFS snapshot/VM snapshot 回滾。不得將其稱為完整斷電安全證明。

### 4.5 平台與品質閘門
CI 只有 `macos-15` 單一 runner，沒有明確 arm64/x86_64 matrix；macOS 13 deployment target 未在 macOS 13 執行。沒有完成 fuzz campaign、TSan/ASan 或跨架構硬體驗證。CI 成功只證明該 runner 的當次 build/test/workflow 通過。

### 4.6 Recovery 語意與資料保留
`syntheticHistory` 合併 terminal verified 與 aborted-before-dispatch；只表示存在 terminal fixture record，不代表硬體成功。未知 ID、缺失紀錄與 storage uncertainty 回傳 unavailable。沒有 production retention、刪除、封存或使用者復原 UX。

## 5. Production 開發前必須取得的決策

以下是阻擋項目，未決前不得開啟 production listener 或硬體寫入：

1. App / Helper 正式 Team ID、Bundle ID、簽署憑證與 designated requirement。
2. LaunchDaemon、SMAppService 或其他部署型態；Helper 是否需要 root 權限及最小權限清單。
3. 支援的最低 macOS 版本、Intel x86_64 與 Apple Silicon arm64 範圍。
4. Trusted console user、fast user switching、logout、sleep/wake、update/revoke 的身份與 session invalidation 政策。
5. Root-owned state directory、journal、fsync/rename 保證、備份還原及 anti-rollback/freshness strategy。
6. Recovery 結果的正式分類、保留期限、刪除政策及使用者確認流程。
7. 實際電池控制能力的硬體證據、允許範圍、緊急停止、原始設定保存與獨立 readback 驗收。

## 6. 下一階段建議

候選任務：**CG-P08-012-R01 — Production XPC prerequisites and architecture decision record**

只整理上述決策、Apple 平台證據、威脅模型及測試計畫。不得預設使用者已核准 Team ID/Bundle ID、root 權限、LaunchDaemon、SMAppService 或任何電池寫入能力。

## 7. 安全結案聲明

- P08-011：離線 fixture prototype 五個範圍驗收完成。
- Production XPC：未實作。
- 正式 Helper / service registration：未實作。
- Production peer authentication：未實作。
- Root-owned production storage / anti-rollback：未實作。
- Physical battery control：未開放。
- 不可將 CI #104 成功解讀為正式電池控制已安全或可用。