# CG-P04-010 — 階段驗收與實機唯讀採樣
前置 CI #37 (47467024210) 全步驟 success，271 XCTest 方法。P04-010 新增 8 tests，預計 279，必須以本次 CI 為準。此文件不宣稱 P04 真實硬體完成。
## 軟體交付
P04-001 research、002 compatibility、003 typed backend、004 registry discovery/fixture decode、005 ARM、006 Intel、007 charging transaction、008 discharge、009 system handover：已通過前置 CI；010 unified read-only acceptance inventory 待本次 CI。所有原有 full/focused regressions 保留。
- HardwareAcceptance.collect uses one public monitoring snapshot for DiagnosticReport and CompatibilityMatrix, architecture-specific assessment, conditional SMC registry discovery; host identity checked before/after sample and after discovery. Mismatch discards architecture/SMC results and forces fallback; nested initial diagnostic/compatibility are descriptive initial observations only, not effective selection. Rosetta selects hardware architecture. No native key read, setter, installation, shell, network, or production authorization. No mock CLI; internal fixture injection only.
- Static nine blockers are always returned, not a dynamically satisfiable authorization checklist. No evidence-import or bypass API. Reports have executionAuthorized/physicalMachineVerified/nativeControlImplemented=false. SMC discovery is not a native key capability. Identity comparison is not attestation. Only single local sample, not atomic or freshness guarantee.
## 實機唯讀採樣（operator optional, after CI)
使用目前已通過 CI 的 commit，於 macOS 開發工具已安裝的 ChargeGuard checkout 根目錄執行：
```sh
swift run chargeguard-cli --hardware-acceptance
```
用途：SwiftPM build/run 唯讀 CLI，輸出 JSON 到 stdout；不使用 sudo、不安裝 Helper、不改電池設定。首次 build 可產生 .build artifacts。若 toolchain 尚未安裝，先停止，不自動安裝。可選擇將 stdout 重導至自己指定的新檔（注意 shell > 會覆寫既有檔案），不要求上傳。檢視 model/version/build、snapshot presence/SOC/powerSource/isCharging、adapterConnection unknown 與 details source；原生 charge limit 若使用者可見，僅手動查看，不更改。不得為採樣而充到指定 SOC、放電、加熱、修改系統安全設定或關閉其他工具。若正常使用中本來就有接電/電池狀態變化，可另取第二份樣本；需保存實際操作背景，不能把 AC state 當成 physical adapter connection。睡眠喚醒另用既有 --watch 作使用者同意的唯讀事件測試。只分享必要欄位，報告含機型/OS build/time/電池資料，不含主機序號/硬體 UUID/帳號/網路位址；分享前自行檢視。
優先 M2 Max MacBook（實際 model/build 以採樣為準）；Intel T2/non-T2 notebook 目前無確認實機；Mac Pro/iMac/VM 可作無內建電池及 fallback 測試，不能認證 notebook 控制。所有 physical rows 均 notRun，不推定支援。
## 未完成門檻與審查
| Gate | 現況 |
|---|---|
| Native writer | absent, Apple Silicon/Intel only read-only |
| Per-model/OS build/firmware evidence | no physical evidence, model heuristic only |
| Independent physical readback | absent, mock telemetry correlated/synthetic |
| Original system settings and restoration | no captured original native limit, mock systemManaged not physical restore |
| OS-enforced named XPC peer auth/signed helper | absent, anonymous test transport only |
| Protected cross-process single writer and crash recovery | fixture single writer, no durable authorization or auto-repair |
| Competing controllers | no trusted detection/arbitration |
| Physical acceptance | not run; no machine or hardware test access |
| Explicit operator consent | not granted for real writes |
No real writes until all applicable gates independently qualified and operator explicitly approves a bounded reversible test. Preserve SIP/FileVault/firmware protection; no unknown key probing, no forced discharge for battery aging. No automatic re-acquire by deleting journal; latest checkpoint is not audit log. Review lock is not proof of physical safety; service/clock/IPC faults can leave unresolved physical state if future writer introduced. Need independent protected recovery before writer.
## 後續
P04 software foundation only; P04 physical qualification stays open. P05 thermal/sleep/notification/MagSafe begins with mock and public read-only paths; P06 UI may expose monitoring and clearly labeled simulations only; P07 formal security, packaging, recovery and hardware qualification must precede shipping any real controls. Do not treat CI pass as product feature completion. No external dependencies or new private API in this change.
