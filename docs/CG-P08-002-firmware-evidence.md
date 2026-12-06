# CG-P08-002 — Firmware 與硬體能力鑑別
日期：2026-12-06。前置 CG-P08-001 commit 3a4e5547d570c13d77bc237658957fe929b64ace；CI #73 (47594160128) success。

## 1. 目標與安全邊界
本任務新增獨立唯讀診斷 `chargeguard-cli --firmware-diagnose`，收集 model identifier、macOS version/build、System Firmware/Boot ROM、OS Loader、chip type 及 iBridge model/build 候選資訊。所有資料都以 allowlist 輸出；不輸出序號、硬體 UUID、Provisioning UDID、iBridge boot UUID、原始 System Profiler JSON 或 stderr。
- 不使用 sudo，不安裝 Helper，不寫 SMC/IORegistry/PowerUI，不讀寫原生 charge-limit preferences。
- 不讀取私有 entitlement，不推斷 Apple Silicon/Intel 的實際控制權限。
- `system_profiler` 僅限 `SPHardwareDataType` 和 `SPiBridgeDataType`，使用系統內建唯讀命令，指定 15 秒工具 timeout；輸出上限 256 KiB。
- System Profiler 原始 JSON 可能包含個資欄位；程式只取 `machine_model`、`boot_rom_version` / `system_firmware_version`、`os_loader_version`、`chip_type`、`ibridge_model_name`、`ibridge_build`。其他欄位一律忽略，不寫檔、不回傳、不記錄。
- 先取得 HostIdentity，收集 System Profiler，再讀一次 HostIdentity。前後不同即丟棄 firmware 綁定資料，標記 identityChanged。
- System Profiler 的 machine_model 必須與 HostIdentity.model 完全一致，否則 firmware 欄位不會綁定到該主機。
- iBridge 有回報只能列為 observed evidence；未回報不代表沒有 T2。model catalog 的 t2Expected/nonT2Expected 仍只是型號推測，actualT2Present 永遠 unknown/nil。
- nativeChargeLimitInspection 固定 notInspected；不藉此宣稱 Apple native limit 可程式化讀取。

## 2. 來源及欄位語義
- Apple IOKit `IORegistryEntryCreateCFProperty` 會建立 Registry property 的 CF snapshot；但該 API 本身不保證某個 firmware key 存在或其跨機型語義：https://developer.apple.com/documentation/iokit/1514293-ioregistryentrycreatecfproperty/
- Apple IOKitLib 提供 Registry property / iterator API；本任務不遍歷全 registry、不讀取序號或 UUID：https://developer.apple.com/documentation/iokit/iokitlib_h
- macOS System Profiler 的硬體資訊範例可見 `boot_rom_version`、`os_loader_version`、`machine_model`；新 Apple Silicon 輸出範例亦使用 `boot_rom_version`。這是系統工具輸出 schema，不是穩定公開的第三方 API 契約：https://github.com/vladkens/macmon/issues/47
- Intel T2 的舊機型可能將 iBridge build 資訊呈現在 SPiBridgeDataType；該欄位僅作輔助證據，不當作晶片 attestation。
- OS build 仍由既有 HostIdentityReader 的 `kern.osversion` 取得；System Profiler firmware version 與 OS build 是不同欄位，不可互相替代。

## 3. 輸出 Schema
`FirmwareDiagnosticReport` schema 1 / revision CG-P08-002-v1：
- host：既有 HostIdentity（model、OS version/build、process/hardware architecture、Rosetta flag）。
- identityConsistent：前後 HostIdentity 是否一致。
- firmware.status：available / partial / identityMismatch / identityIncomplete / identityChanged / commandFailed / invalidOutput / conflictingFirmwareFields / unsupportedPlatform。
- firmware.source：systemProfiler / none。
- reportedModel / modelMatchesHost：System Profiler model 與 HostIdentity 的比對結果。
- firmwareVersion / firmwareField：優先使用 boot_rom_version；若不存在才使用 system_firmware_version。兩者同時存在且不一致時拒絕選擇。
- osLoaderVersion、chipType、iBridge.status/modelName/build：只在 identity match 後回傳；iBridge 狀態不代表實際 T2 存在。
- intelModelEvidence：沿用既有有限型號目錄，只有 t2Expected / nonT2Expected / unknown；非實體晶片驗證。
- actualT2Present：不設定，維持 nil。
- nativeChargeLimitInspection：notInspected。
- physicalMachineVerified、executionAuthorized：固定 false。

所有版本字串限制 128 bytes、可列印 ASCII；model identifier 限 64 bytes 安全字元。未知、缺失、格式錯誤均保留狀態，不填預設值。

## 4. 測試與 CI
新增 FirmwareEvidenceTests，使用 fixture JSON 注入，不呼叫真機 System Profiler。涵蓋：
1. Apple Silicon Boot ROM / OS Loader / chip type 欄位解析。
2. Intel iBridge observed 與 model catalog 候選分離。
3. iBridge 未回報不推定 non-T2。
4. model mismatch 時不綁定 firmware。
5. host model 缺失時 identityIncomplete。
6. Boot ROM 與 system firmware 衝突拒絕。
7. malformed / oversized / command failure。
8. 前後 HostIdentity 改變時丟棄證據。
9. 序號、UUID、Provisioning UDID、iBridge boot UUID 不出現在輸出。
10. 所有授權及實體驗證旗標維持 false。
CI 增加一次真實 runner 的唯讀 system_profiler smoke；不要求 firmware 必須存在，因 CI runner 可能回報 partial/unknown。此 smoke 只驗 schema、allowlist、模型綁定及 false authority flags，不是 ChargeGuard 支援機型認證。

## 5. 已知限制
- System Profiler JSON keys 是系統工具輸出，可能隨 macOS 改變；schema 變動時應回報 invalidOutput，而非猜測。
- Firmware version 是版本識別，不代表韌體功能表、SMC key 可用性、PowerUI API 可用性或 entitlement。
- iBridge missing 不等於 non-T2；T2 model catalog 不是實體 chip probe。
- M2 Max 真機的實際值尚未收集；本次 CI 只在 GitHub macOS runner 執行，不能代替使用者 Mac 的實機證據。
- 未建立 firmware allow/deny version list；資料先收集、再由後續研究建立受控相容性規則。
- 未修改 BackendResolver.production；所有 production execute 仍拒絕寫入。

## 6. 下一步 CG-P08-003
建立原生設定原始狀態 snapshot、外部變更偵測、復原狀態機設計；先以 mock / fixture 驗證。未完成原始設定保存與可驗證 restore 前，不得開始任何實機寫入。
