# CG-P08-013 — BAT-102 Mock Multi-user Regression

日期：2026-12-07（台灣時間）

## R01 evidence
CG-P08-013-R01 commit `5bb16a7722ce8af9fff97e113d7c3b1bfc2efd57`；CI #114 / Run ID 47676011723 / Job ID 146165873100 / success。已讀取實際 job log：62 steps success，575 XCTest methods、0 failures；BAT102MultiUserFixtureTests 9 methods 全部成功。Run Attempt 未由 connector 提供，不推定。

## R02 scope
新增 5 XCTest methods（合計 14），涵蓋 sleep 前後、wake fresh console、精確 synthetic audit logout、verified revision 保持、disconnect/reconnect。使用既有 offline coordinator；只修改 test target，不變更 production API、權限或 CI。Full swift test 自動發現測試。R02 commit `3ef96e5656e95c63eba6cd3b9ec59d8d9960d803`；CI #115 / Run ID 47678212121 / Job ID 146172861706 / success；實際 log：62 steps success、580 XCTest methods、0 failures，14 BAT-102 methods 全數成功。Run Attempt 未提供。

## Acceptance tracking
本表為 mock scenario coverage，不是 production acceptance；R01/R02 已有對應成功 CI，R03 待驗證。即使測試通過，仍需逐項核對原規格的全域 assertions。

| Cases | Coverage | Evidence |
|---|---|---|
| 001–007, 009–012, 014–016, 018, 027, 029, 034 | R01 scenario regression | CI #114 |
| 008 | 部分：UID/PID/audit/console，R03 補 host/service/version binding；仍非 OS identity，R03 待驗 | CI #114 |
| 019–021 | R02 sleep/wake scenario | CI #115 |
| 017 | 部分：精確 audit logout，非真實 FUS background session | CI #115 |
| 026 | 部分：logout/sleep，未做 durable restart | CI #115 |
| 035 | 部分：disconnect/reconnect，未做 UI process restart / recovery lookup | CI #115 |
| 013, 033 | 部分：R03 concurrent callers / serialized test gate，非真正 OS 跨 UID | pending R03 CI |
| 022 | 部分：R03 synthetic service generation，未真正 reopen | pending R03 CI |
| 030 | 部分：R03 synthetic host mismatch，未驗證 journal migration | pending R03 CI |
| 031 | R03 protocol/service version rejection | pending R03 CI |
| 023–025, 028, 032 | 尚未完成 BAT-102 專屬 fixture 驗收 | open |

注意 R01 busy case 是同 synthetic peer 的兩條 connection，不能稱為兩個獨立 process。UI preference 與 target revision 為測試層 in-memory model，不是正式跨 UID privacy 或 durable target proof。睡眠與喚醒由 fixture driver 注入，不呼叫 OS。既有 P08-011 對 durable reopen/race 的證據可供後續重用，但不自動算為 BAT-102 完成。特別是現有 coordinator reopen 遇到 prepared 記錄一律 reviewRequired，與 BAT102-AC-023 可證明未 dispatch 時 abort 的條件存在缺口；不可在未證明 durable evidence 前放寬該行為。

## R03 scope
新增 5 XCTest methods，合計 19。Host identity/generation mismatch 採 fail-closed latch，不採用外來 Host。Service restart 為 synthetic generation event，不是 durable restart；版本只接受 v2。競態使用 concurrentPerform + test-only NSLock 序列化兩個 event caller，依事件順序檢查 abort/admission 或 review，並不代表 production race/跨 UID 安全。未變更 production source 或 workflow。R03 CI 待驗。

## Next
CG-P08-013-R04：核對 R03 CI，補 durable reopen、外部狀態衝突、journal fault 及 AC-023 缺口的證據；在未證明 durable abort 安全前保持 reviewRequired。Production XPC、root service、hardware writes 保持 denied，正式角色/權限仍待專案擁有者核准。
