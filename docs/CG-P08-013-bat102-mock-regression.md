# CG-P08-013 — BAT-102 Mock Multi-user Regression

日期：2026-12-07（台灣時間）

## R01 evidence
CG-P08-013-R01 commit `5bb16a7722ce8af9fff97e113d7c3b1bfc2efd57`；CI #114 / Run ID 47676011723 / Job ID 146165873100 / success。已讀取實際 job log：62 steps success，575 XCTest methods、0 failures；BAT102MultiUserFixtureTests 9 methods 全部成功。Run Attempt 未由 connector 提供，不推定。

## R02 scope
新增 5 XCTest methods（合計 14），涵蓋 sleep 前後、wake fresh console、精確 synthetic audit logout、verified revision 保持、disconnect/reconnect。使用既有 offline coordinator；只修改 test target，不變更 production API、權限或 CI。Full swift test 自動發現測試。R02 CI 尚待驗證。

## Acceptance tracking
本表為 mock scenario coverage，不是 production acceptance；所有 R02 欄位需待對應 CI。即使測試通過，仍需逐項核對原規格的全域 assertions。

| Cases | Coverage | Evidence |
|---|---|---|
| 001–007, 009–012, 014–016, 018, 027, 029, 034 | R01 scenario regression | CI #114 |
| 008 | 部分：UID/PID/audit/console，尚缺 host/service binding | CI #114 |
| 019–021 | R02 sleep/wake scenario | pending CI |
| 017 | 部分：精確 audit logout，非真實 FUS background session | pending CI |
| 026 | 部分：logout/sleep，未做 durable restart | pending CI |
| 035 | 部分：disconnect/reconnect，未做 UI process restart / recovery lookup | pending CI |
| 013, 022–025, 028, 030–033 | 尚未完成 BAT-102 專屬 fixture 驗收 | open |

注意 R01 busy case 是同 synthetic peer 的兩條 connection，不能稱為兩個獨立 process。UI preference 與 target revision 為測試層 in-memory model，不是正式跨 UID privacy 或 durable target proof。睡眠與喚醒由 fixture driver 注入，不呼叫 OS。既有 P08-011 對 durable reopen/race 的證據可供後續重用，但不自動算為 BAT-102 完成。特別是現有 coordinator reopen 遇到 prepared 記錄一律 reviewRequired，與 BAT102-AC-023 可證明未 dispatch 時 abort 的條件存在缺口；不可在未證明 durable evidence 前放寬該行為。

## Next
CG-P08-013-R03：先核對 R02 CI；補強 host/service generation、跨使用者事件競態及 durable recovery 的規格差異。Production XPC、root service、hardware writes 保持 denied，正式角色/權限仍待專案擁有者核准。
