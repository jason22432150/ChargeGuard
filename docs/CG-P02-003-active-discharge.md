# CG-P02-003 — 維持電量與主動放電（僅模擬）
前置 CI #7 (47324672721) success。
- AdapterConnection connected/disconnected/unknown 與 PowerSource adapter/battery/unknown 分離。真實 SystemBatteryReader 不推定實體連接狀態，暫留 unknown；模擬資料明確指定。新 mock pluggedDischarging = connected + battery supply，並非物理測量。
- Maintain: >= upper hold；Discharge: strictly > upper 且 fresh、有效、enabled、mock、connected、adapter supply 才開始；等於 upper hold。未擁有放電狀態但 connected + battery supply 時 monitorOnly，不推定是本程式造成。
- PolicyMemory discharging/restoringAdapter 為純模擬 desired-state，不是硬體所有權或確認。持續放電允許 adapter/battery supply（連接已知）；到達目標、設定改變、停用、睡眠、拔電、未知資料或失效時產生 restoreAdapter 意圖；在 fresh mock connected + adapter supply + valid fields 觀察前保持 restorePending，不直接重新放電。恢復後第一輪只 hold/allow；下一輪可依新設定重新評估，並非永久鎖定。跨 real/unsupported snapshot 清除模擬 memory，永不產生真實 intent。
- 復原觀察不代表硬體寫入確認，未建立 executor、timeout、retry、持久化 journal 或實體 adapter recovery。後續 P02-005/P03/P04 處理完整故障/復原證據。熱保護與絕對低電安全尚未完整；不得將本模擬策略接到真實硬體。
- 新增 10 個測試方法，涵蓋界線、充電器與供電分離、所有權、完成復原、設定變更、停用、sleep/stale/拔電、真實來源隔離、模擬資料。沿用既有 CI；CLI --mock pluggedDischarging 可展示資料，不執行策略或真實放電。
- BAT-012–015 純模擬部分已建立；實機、通知及 UI 待後續。
