# CG-P07-003 — GUI 人工驗收
前置 CI #62 (47513611587) success, 428 XCTest + 17 Python unittest methods.
本階段只建立操作程序與證據格式，未執行任何真實 GUI 驗收。使用自己的 Mac 或隔離測試帳號，先取得操作同意；不使用 sudo、關閉 SIP、安裝 Helper、注入事件或新增系統權限。不透過 CI 啟動 GUI。測試會更改 ChargeGuard 自身偏好（與同 bundle ID 的既有開發版共用）；若已有重要設定，改用獨立測試帳號。不要清空現有 defaults、不強制結束其他 App、不修改系統充電或通知設定。保留原有系統外觀/VoiceOver 狀態，測完還原；無法操作則記 pending。
## 操作方法
在通過 CI 的完整 SHA 乾淨 checkout 中，使用 P07-002 封裝程式建置並驗證同一個 package。以下 REVIEWED_SHA 與 PACKAGE 指的是操作者已確認的完整 SHA 和封裝路徑，須先設定為實際值。GUI 報告可存於 checkout 外的新檔案；shell noclobber 避免覆蓋舊報告：
```bash
(set -C; python3 -B scripts/gui-acceptance.py --expected-commit "$REVIEWED_SHA" --package "$PACKAGE" > "$HOME/ChargeGuard-gui-review.json")
```
命令只檢查封裝完整性、建立全 pending JSON，不會啟動 App。先確認成功，再由 Finder 開啟該 package 裡的 ChargeGuard.app。先正常結束其他同 bundle ID 的 ChargeGuard 開發版，避免 LaunchServices 開啟既有程序；若發現不符、Gatekeeper 拒絕或無法確定啟動來源，停止測試並記錄，不略過安全機制。驗收時僅使用 App 提供的按鈕及正常 macOS 介面。每項測完修改 JSON 的對應 status；pass 必須是實際觀察到預期結果；fail 與 notApplicable 須附簡短原因。host 欄位由操作者填入機器類型、macOS 版本/build、顯示器數目與實際是否有內建電池（不確定填 null）。不填姓名、序號、路徑、電池原始紀錄或畫面；note 最多 240 字且單行。operatorAcknowledged 僅在確認報告忠實反映實際觀察後設 true。若不方便測試留 pending，不猜測。
```bash
python3 -B scripts/gui-acceptance.py --expected-commit "$REVIEWED_SHA" --package "$PACKAGE" --validate "$HOME/ChargeGuard-gui-review.json"
```
只驗證 JSON 格式、封裝綁定與狀態，輸出摘要，不執行任何程式。合法 pending/fail 報告也回傳 exit 0；看 result 而非 exit code。operatorReportedPass 只代表該封裝及該操作者所填環境的 GUI 結果，非獨立驗證或所有機型通過。驗證器綁定完整 commit/tree、architecture、manifest SHA-256、executable SHA-256；同時修改報告和無簽章封裝仍可偽造，不能證明 GUI 真實操作、身份或機器真實性。
## 案例清單（20）
| ID | 操作 | 預期 |
|---|---|---|
| GUI-001 | 新測試帳號首次開啟 App；閱讀說明、確認後正常退出重開 | 初次一般與關於、明確唯讀限制；確認後不再強制開引導；版本顯示與 plist 一致 |
| GUI-002 | 從狀態列反覆開關 Popover 10 次並展開詳細資訊 | 無閃退、重複圖示、無法關閉或錯位 |
| GUI-003 | 有內建電池的 Mac 觀察電量、供電、充電、時間與詳細資訊 | 有效時顯示合理電量；未知欄位顯示未知/—；溫度及容量標示未驗證；不把估算當官方最大容量 |
| GUI-004 | 無內建電池環境開 Popover，切換動態及百分比模式 | 無內建電池或未知狀態，不顯示假 0% 或舊值，無虛構剩餘時間 |
| GUI-005 | 外觀逐一套用固定、動態、百分比、剩餘時間 | 選單列立即更新，資料缺失時安全 fallback；文字不截斷 |
| GUI-006 | 彩色、單色與供電指示套用/取消；以正常現有供電狀態觀察 | 取消不變更已保存外觀；固定模式保持固定；指示與有效觀測一致，未知不猜測。不為驗收強迫充放電 |
| GUI-007 | 外觀修改但不套用，關閉再開設定；取消修改；明確套用後退出重開 | 草稿與已保存值分離；正常重開保留已保存值 |
| GUI-008 | 套用隱藏，確認 Dock、設定視窗與 App 選單；關閉視窗，點 Dock 重開，再恢復選單列 | 僅在替代入口可用時隱藏；恢復時圖示先回來；若無法隱藏/恢復記 fail |
| GUI-009 | 隱藏模式下 Cmd+Q 正常退出，從 Finder 重開同一 bundle，恢復圖示 | 重開時可由設定/Dock 找回；不需要終端或強制結束 |
| GUI-010 | 外觀還原先取消再確認 | 取消保留偏好，確認後回預設固定、單色、可見；其他分頁設定不變 |
| GUI-011 | 一般語言逐次保存繁中、簡中、英文及跟隨系統，每次正常退出重開 | 保存提示重啟生效、實際文字正確、沒有截斷/空白/混用（系統控制項例外） |
| GUI-012 | 用 macOS 正常介面手動切換淺色與深色，再復原 | 選單列和設定、Popover 文字圖示均可讀，不需第三方工具 |
| GUI-013 | 使用原有或自願開啟的 VoiceOver、鍵盤 Tab/Shift-Tab，操作設定、退出、恢復入口，再復原原狀 | 可辨識控制項、狀態、焦點、切換與結束；不可達或無法測試記 fail/pending |
| GUI-014 | 有至少兩個顯示器時，在各顯示器正常開啟可見選單列及設定 | 無錯位或不可達視窗；若僅一個顯示器可填 notApplicable |
| GUI-015 | 策略模擬設有效上下限、再造無效區間，取消/保存並查看固定模擬情境 | 無效不可保存；有效模擬結果有原因，非真實電池操作 |
| GUI-016 | 策略頁修改但不保存，查看 MagSafe 上限；保存後再看 | MagSafe 只使用已保存的策略上限；預覽與實際燈號分離 |
| GUI-017 | 通知頁查詢目前權限、試模擬事件、靜音、下一日 | 只查詢，不請求、不發送通知；固定時間軸、靜音及次日恢復標明模擬 |
| GUI-018 | MagSafe 模擬選 USB-C、未知及 MagSafe 2/3；改模擬熱保護、休眠狀態 | 不相容/無效時保留系統管理偏好；綠燈只為模擬，無實際 LED 操作 |
| GUI-019 | 在隔離測試帳號逐一保存五個分頁偏好，再單獨確認還原一頁 | 只改該頁偏好；語言/外觀/策略/通知/LED 彼此獨立；恢復測試前可知偏好 |
| GUI-020 | 正常退出，從 Finder 重開同一封裝；觀察無重複圖示、可退出 | 無殘留視窗、無重新啟動服務或重複圖示；僅正常退出觀察，不證明崩潰復原 |
GUI-003 與 004 依電池有無擇一適用，另一項可 notApplicable；未知則兩項 pending。GUI-014 僅單顯示器時可 notApplicable。其他案例不可跳過為通過。報告只代表一個環境，跨環境驗收仍未完成；本階段不改 UI、不聲稱實機問題已修復。任何卡住/失去入口時先用已存在的正常 Dock/App 選單退出；若不可用，停止記錄失敗，勿執行不明系統修復指令。
## CI
10 Python unittest 新方法 (27 Python + 428 XCTest = 455)，驗證 pending、失敗優先、可跳過條件、版本綁定與授權隔離。CI 在 P07-002 同一個封裝上建立模板並驗證全部 pending；不啟動 GUI，不上傳報告。實機 GUI 尚待操作者，P07-004 獨立處理電池與休眠實機觀測。
