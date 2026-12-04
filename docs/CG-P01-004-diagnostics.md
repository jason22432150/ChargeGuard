# CG-P01-004 — 唯讀診斷及 P01 驗收
前置 CI #3 (47321346216) success。
- HostIdentity：OS 版本/build、hw.model（非序號）、process architecture、hardware architecture、Rosetta。sysctl.proc_translated 依 Apple https://developer.apple.com/documentation/apple-silicon/about-the-rosetta-translation-environment 。不以架構判斷控制支援；VM/無電池不是同一概念，不偵測或保證真實硬體。
- 10 項 capability records：observed/simulated/unsupported/unknown，全部 controlAuthorized=false。observed 只代表一次讀取有 SOC，非完整驗證。不存在 verified 寫入能力。mock 報告不授權真機。
- DiagnosticCode 和 severity 結構化，缺欄位/未知/無電池/模擬/不支援分開；不可將 unknown 一律稱 API 失敗。--diagnose 僅單次讀取。--watch --log-events 將精簡事件 JSON 寫 stderr，快照仍 stdout；不含電量、序號或型號，不持久化、不上傳。無 log-event 參數則不新增事件 log。
- IOPS kIOPSBatteryHealthKey (https://developer.apple.com/documentation/iokit/kiopsbatteryhealthkey) 只映射 Good/Fair/Poor；不認得值為 nil。不是系統設定最大容量百分比，後者仍待研究。未讀取健康 condition 詳細原因或完整字典。
- CLI 使用 swift run chargeguard-cli --diagnose（讀本機環境和快照，不改設定），swift run chargeguard-cli --diagnose --mock charging（模擬電池，host 仍是真實執行環境），swift run chargeguard-cli --watch --count 2 --log-events（兩筆更新後停止，事件記錄走 stderr）。
## P01 acceptance
- BAT-016/026–029：唯讀模型/解析/CLI 測試，無 UI；實機待驗。
- BAT-018–025：診斷欄位/估算與來源，registry 全部未驗證，不供控制；Apple 最大容量未取得。
- BAT-030：時間 nil 並未區分 unlimited/unknown，仍待後續。
- BAT-044/046：事件訂閱及 mock 生命週期，合蓋/睡眠實機未驗。
- BAT-096–102：執行環境辨識，不等同各 OS/機型相容性驗收；未新增雙架構 CI。
- BAT-105–108：事件合併/有限監測/診斷基礎；尚無效能實測、故障復原或完整 UI。
- 其餘需求尚未實作；所有 108 項仍遵循原 README 候選基準，不能以 P01 CI 通過代表完成。
P01 軟體基礎交付以本 commit CI 通過為準，硬體與發行驗收獨立。下一步 P02 純策略、設定驗證、遲滯、故障復原意圖、無寫入模擬。
