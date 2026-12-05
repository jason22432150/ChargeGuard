# CG-P05-010 — P05 階段驗收與 P06 交接
前置 CI #48 (47488671621) 全步驟 success，353 XCTest methods。新增 8 methods，預計 361，仍須本次 CI。P05 軟體基礎 9/10 verified，10/10 submitted after this commit. 不代表 BAT 功能實機完成。
| 任務 | 軟體交付 | 實機或產品限制 |
|---|---|---|
| 001 | 溫度證據隔離 | registry 單位/感測器語意未驗證 |
| 002 | 有界採樣 | 同步逾時不能中斷 OS I/O |
| 003 | 模擬充電過熱 | 無真實 writer 或獨立電流觀測 |
| 004 | 模擬放電受限復原 | 無自動取消/救援 |
| 005 | 模擬降溫 | 固定 SOC、明確 fixture evidence、重複交易 |
| 006 | 通知預覽 | 無持久化偏好、實際傳送、事件訂閱 |
| 007 | 唯讀休眠喚醒監測 | 無實際合蓋、效能及耗電驗收 |
| 008 | 模擬休眠策略 | 15s owner expiry，無長休眠復原 |
| 009 | MagSafe 目錄與預覽 | 無線材辨識、native LED read/write/restore |
| 010 | 跨模組回歸及唯讀 UI 呈現契約 | 待本次 CI；未建置 GUI |
## ReadOnlyPresentationSession
Core-only serial in-process consumer owns MonitorThermalCoordinator; create one instance per BatteryMonitor start. consume synchronously at emission, presentation(now:) uses same uptime clock on caller-driven refresh; stop terminal, new instance on restart. No native notification, UI timer, persistence, backend or control. Reject mock/unsupported snapshot, malformed/replayed/foreign/out-of-order monitor envelope, nonfinite/backward uptime; clear cached data on fault. No current snapshot during sleep, after stop, missing/unknown battery or stale at >=60s from acquisition start. NoBattery explicit; incomplete fields remain nil, inconsistent battery+charging hides power/charging claims. Temperature diagnostic candidate with independent age from accepted thermal observation window (may be older than battery); expires >=60s, never physically verified; no raw registry details. All authorization/availability flags false; do not treat IOPS provenance as cryptographic evidence. Report must be re-rendered with current uptime; no asynchronous timer in this layer. 60s UI display bound provisional, independent of configurable BatteryMonitor maxAge, not safety deadline.
## Cross-module regression
Tests combine actual mock journal/ACK/readback with notification mute and MagSafe preference (not dispatch), uncertain sleep command retains checkpoint and disables LED preview, notification clock failure cannot affect completed cooldown verification. Fixture notifications explicitly provided, not a production bridge. No mock result promoted into read-only UI. Existing full CI retained; P05 integrated acceptance filter covers all P05 suites.
## P06 recommended task breakdown (provisional)
P06-001 native SwiftUI/AppKit menu bar shell, read-only target depends on Core/Monitoring only; no helper mutation or native writer. P06-002 read-only view model lifecycle and freshness; P06-003 menu icon variants and accessibility; P06-004 battery information popover; P06-005 preferences schema and safe draft settings; P06-006 explicitly labeled policy/thermal/sleep simulation previews; P06-007 notifications UI and authorization flow (no OS delivery until bundled-app acceptance); P06-008 MagSafe preview/preferences; P06-009 localization/onboarding/accessibility; P06-010 UI integration and acceptance. Exact UX and task split can be revised; no settings change implies physical execution. UI must distinguish requested policy, verified mock operation, observed system telemetry and unavailable real controls. Never present simulated green LED or cooldown completion as real state. Keep nine P04 gates open; P07 must include actual security, packaging, restore and physical qualification, not just smoke tests. Real control remains disabled. No native app created in P05-010.
