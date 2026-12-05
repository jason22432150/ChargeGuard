# CG-P06-010 — GUI 整合驗收與 P07 交接
前置 CI #59 (47505579396) success, 422 XCTest methods; P06-001–009 software baseline verified.
## Software integration
- Cross-store regression uses isolated UserDefaults suite, all five preference keys, independently loaded records and per-key corruption with unchanged byte data for other keys. Policy saved threshold vs unsaved draft, explicit simulations, observed data/expiry and no-authority assertions, language selection isolation. Tests use constructed IOPS-labeled snapshots, not real sensor access or authenticated evidence.
- Lifecycle fix: anchor expiration to the actual presentation evaluation timestamp (monitor emission or current uptime), not timestamp after publishing to synchronous subscribers. Recheck at next run-loop turn if already due; invalid clock fails closed. Stop remains idempotent including stopped presentation. Main run loop scheduling still not a hard real-time deadline. No extra hardware reads.
- Visibility gate: check settings window visible and not miniaturized after attempting to show it, as well as regular activation and app menu. Retain menu item if any gate fails. Actual Dock/reopen/window accessibility remains unverified.
- Headless self-check exposes compile-time feature flags, supported languages and explicit unavailable LED/helper/notification/physical control. Existing bundle/dependency isolation check asserts all. Not a physical capability probe, no settings access, no NSApplication startup. No new app dependencies.
- 6 new XCTest methods (expected 428 total), full CI and focused P06 regressions. All previous tests retained. P06-010 submitted, acceptance pending CI.
## P07 proposed sequence (provisional)
| Task | Deliverable and gate |
|---|---|
| P07-001 | Read-only qualification matrix, pinned source build, operator-run macOS test protocol and evidence format. No privileged changes. |
| P07-002 | Local development packaging and artifact integrity, reproducible build inputs, architecture verification. |
| P07-003 | Actual menu bar/popover/preferences/onboarding/language/Dock/VoiceOver manual acceptance, appearance recovery. |
| P07-004 | Real read-only battery/temperature/OS version and sleep/wake qualification; Intel/ARM/desktop/VM distinctions. |
| P07-005 | CPU/memory/read frequency/long-run and restart measurements, failure injection. |
| P07-006 | Notification authorization and login item design/acceptance (separate opt-in, no silent install). |
| P07-007 | Signing identity, bundle ID, security review, distribution and licensing decisions. |
| P07-008 | Privileged control eligibility review and independent evidence plan; no enablement unless all P04 gates and operator approval satisfied. |
| P07-009 | Safe removal, migration and recovery documentation, packaging verification. |
| P07-010 | Read-only release candidate acceptance and explicit release decision; real controls remain unavailable absent separate qualification. |
P07 task split is proposed, not an approved release/signing choice. Do not claim complete BAT-001–108. Hardware writes, native LED, formal helper, automatic login, notification request/delivery, physical control and actual machine acceptance remain outstanding. Physical gates 0/9, no bypass. Development App uses provisional org.chargeguard.development and 0.1.0 build 1, macOS 13 minimum build target, not qualified support range. No binary publication or real app launch in CI. For manual acceptance use operator-owned Mac, explicit approval, no sudo or SIP changes. Evidence must distinguish source build/test, real UI, real telemetry and hardware operations. 
