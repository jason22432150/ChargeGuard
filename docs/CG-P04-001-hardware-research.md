# CG-P04-001 — macOS 底層電池控制研究
日期：2026-12-05。前置 P03 CI #26 (47376502013) success，197 XCTest 方法，僅軟體模擬與唯讀基礎。本文是研究與設計決策，不是控制能力認證。
## 1. 證據等級
A：Apple 官方公開 API / 使用者功能文件（僅在文件適用範圍內）。B：第三方專案維護者公開描述、授權與原始碼入口（尚未逐行審核或本專案實測）。C：ChargeGuard 真機可重現證據（本階段無）。不可把 A 的 UI 功能當成公開 setter，不可把 B 的 key 存在、呼叫成功、作者支援宣稱當成 C。
## 2. Apple 公開路徑
- https://developer.apple.com/documentation/iokit/iopowersources_h ; https://developer.apple.com/documentation/iokit/1523867-iopsgetpowersourcedescription ; https://developer.apple.com/documentation/iokit/1523868-iopsnotificationcreaterunloopsou ：IOPS snapshot/event 優先；字典欄位可能缺失，unknown 不填零。外接電源細節與實際供電來源分開，不以 AC powerSource 推定每個 adapter switch 值。
- https://support.apple.com/zh-tw/102338 ：搜尋摘要確認 macOS Tahoe 26.4+ Apple Silicon 的 80–100% 原生 Charge Limit。完整頁本次擷取受限；不推定可程式化設定。保留 Apple 原生最佳化及限制；需要使用者手動設定時可提供 UI 指引，不以 UI automation、private framework 或 preferences 修改代替正式 API。
- https://github.com/apple-oss-distributions/PowerManagement/tree/main/AppleSmartBatteryManager ：Apple 開放原始碼供 IORegistry 欄位研究；非當前所有機型 firmware 契約。不得把歷史欄位直接當現在的控制語義。
## 3. 第三方研究（README / repository metadata）
| 來源 | 授權（公開頁） | 觀察與限制 |
|---|---|---|
| https://github.com/zackelia/bclm | MIT | Intel 及部分 ARM 的歷史上限機制；README 警告 macOS 15 起 entitlement 限制。不能為相容性關閉 SIP。 |
| https://github.com/charlie0129/batt | GPL-2.0 | Apple Silicon，描述 legacy / firmware / native backend 與 macOS 27 的 upper-only native mode；下限與其他功能須分開偵測。維護者支援宣稱不等於本專案驗證。 |
| https://github.com/killerk3emstar/OpenDente | GPL-3.0 | 作者只明確報告 M4 + Tahoe 測試，其他機型未驗；用作復原及熱保護設計比較。 |
| https://github.com/tyldra/chargectl | Apache-2.0 | Apple Silicon macOS 27；作者描述新版直接 inhibit 路徑受限，改採原生限制加供電切換，並保存原始使用者上限。其私有介面不屬 Apple 公開 API。 |
公開 README 是浮動來源。本次另查 repository head 作後續 source review 起點；head 不代表已審核的程式碼，亦不保證與搜尋快照完全一致：
- zackelia/bclm: https://github.com/zackelia/bclm/tree/ae2c209614755d81bf5b788513dba1d44280a6f6 (main; API license MIT)
- charlie0129/batt: https://github.com/charlie0129/batt/tree/3122539eda08f33fcfa343203df69241406c9df1 (master; API license GPL-2.0)
- killerk3emstar/OpenDente: https://github.com/killerk3emstar/OpenDente/tree/06c5a8199f5c0657374e667073b3aa6a75f50df8 (main; API license GPL-3.0)
- tyldra/chargectl: https://github.com/tyldra/chargectl/tree/f003e6066d7855322d3c88f7aff35ae9479eafbf (main; API license Apache-2.0)
不引入任何第三方程式碼、binary、entitlement、腳本或 dependency。ChargeGuard 授權未定；GPL 專案僅作行為與架構研究，MIT/Apache 也須先審核來源、授權及 notices。
## 4. Backend 決策
| 路徑 | 適用候選 | 本階段狀態 |
|---|---|---|
| PublicMonitoring | Intel/ARM，含 desktop/VM noBattery | 既有唯讀 API |
| NativeChargeLimit | ARM macOS 26.4+ | 官方使用者功能；程式化操作未知 |
| AppleSiliconLegacySMC | ARM 舊 firmware / OS | 第三方研究；未驗證 |
| AppleSiliconFirmwareLimit | ARM 部分 firmware | 第三方研究；未驗證 |
| AppleSiliconNativeManagement | ARM macOS 27 | 第三方研究；私有路徑不能視為公開 API |
| IntelSMC | Intel，分 T2/non-T2 | 歷史方案且 OS 權限限制；未驗證 |
| Unsupported / Mock | 未知、桌機、VM、CI | 禁止真機操作 |
任何 backend 均不能以架構或 OS major 自動授權。依 model identifier、OS product version + build、CPU 架構、firmware evidence（可得時）、backend revision、能力證據選擇。偵測資訊不等於可寫。不可偽造 Apple entitlement、停用 SIP/FileVault、注入系統程序、重啟 powerd 試探或自動切換其他 app 設定。
## 5. 功能與獨立驗證
readBattery（已存在唯讀程式，真機未驗）、inhibitCharge、allowCharge、restoreSystem、forceDischarge、restoreAdapter、hardwareLimit、thermalHold、sleepHandling、magSafeLED。每項分 unknown / unsupported / observed read-only / verified mock / verified physical；read-only 有值不代表可寫；物理驗證不等於運行授權。Native upper limit 不等於 lower latch、禁止充電、接通 AC 或主動放電；供電切換不能當作充電 inhibit 的無條件等價替代。thermal hold 不得強制放電來規避限制。
## 6. P04 驗收矩陣與順序
候選優先 M2 Max MacBook（以實際收集型號及 OS build 為準），再 Intel T2、Intel non-T2 真實 MacBook（目前未確認可用測試機）。macOS 13/15/26/27 均需獨立 evidence；VM、Mac Pro、iMac、CI runner 不認證內建電池控制。macOS 10.15–12 非 MVP 保證。
唯讀採樣：系統/機型/架構、battery presence、SOC、充電旗標、目前供電、電池溫度/電壓/電流/容量之可用性及原生設定可見性；拔插電僅由人在安全條件下另行同意；至少比較兩種電源狀態與 sleep/wake refresh。僅記錄必要欄位，不收集序號、UUID、帳號、網路位址，不自動上傳。禁止安裝、sudo、SMC 寫入、全 key dump、壓力測試。
實機寫入前 gate（全部必要，非本階段已完成）：經獨立 review 確認控制/讀回/restore 語義；取得可信原始狀態與釋放方案；正式 OS peer auth、單一寫入者與持久化復原、第三方控制衝突檢查；操作員另行明確同意；保守 SOC/溫度與外部供電條件、單項有界操作、獨立 readback、失敗即停並保留證據。不得為測試刻意深度放電、加熱、關閉安全機制或使用未知鍵。先設計可驗證 restore 路徑，不宣稱僅有 ACK 即能恢復。尚未具備 gate，因此 P04-002 至 006 先限唯讀/模擬；P04-007 至 010 真實驗收待條件與實機。
## 7. 後續交付
P04-002：版本化 hardware identity / capability evidence matrix、不可變綁定與預設拒絕，區分真機、VM、無電池、unknown；P04-003：typed backend contract 與 mock；P04-004：限定唯讀診斷，不允許任意 raw access；P04-005/006：各架構唯讀 adapter。後續根據證據安排控制驗證，不先寫不受支援的私有操作。P03 production security 尚需補足。本文無實機資料、無控制實作、無新增單元測試；原有完整 CI 保留。
