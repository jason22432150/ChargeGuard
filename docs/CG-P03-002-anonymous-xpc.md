# CG-P03-002 — 匿名 XPC 測試通訊
前置 CI #16 (47331827415) success。
- ChargeGuardXPC SwiftPM library (macOS only): NSXPCListener.anonymous / NSXPCConnection(listenerEndpoint:), @objc Data -> Data reply. 同 process PID 篩選只用於測試隔離，不是正式身分認證。無命名服務、無權限提升、無安裝、無真機讀寫；host 選 mode，預設 statusOnly。最多 8 個 active connections，每條 server connection 只處理首筆，stop 清除連線並 invalidate listener。未實作正式跨程序服務。
- StrictJSON 以 UTF-8、深度限制、decoded key 去重作 structural preflight，Foundation 驗證語法及 schema；request 只接受 flat object（depth 1），response depth <=16。拒絕 escaped duplicate、巢狀 request、非 UTF-8；尚非 canonical JSON（例如數字 lexical form 不保證唯一）。
- IPCReplyValidator 檢查大小、version、UUID correlation、authorization false、success/error payload 排他、已知 error、status/command 一致性、mock source、scenario/record authorization 等關鍵欄位。不是每個 nested payload 的完整型別解碼，不能用於信任真實 helper。
- Client 每次請求建立單一 connection，非阻塞 callback；timeout 預設 5 秒（0.05–30），reply/error/invalidation/timeout 經 lock 保證 completion 至多一次，finish 後 invalidate，不自動重試。callback queue 未指定，UI 須自行 dispatch；timeout 不是取消 server 執行保證。已排程 timeout closure 最多保留空 Pending 到 deadline。沒有全域速率限制或跨 session replay 防護。
- 新增 7 XCTest 方法（3 codec/reply、4 macOS anonymous roundtrip/timeout/stop），CI 不安裝 privileged service。真實 peer code signing requirements、UID/active console authorization、服務端 rate limit、正式跨程序 integration、完整回覆 schema 及 request lifecycle 仍待後續。dropReplies 為 host-only test injection，無 wire command。
- Apple API：https://developer.apple.com/documentation/foundation/nsxpclistener ; https://developer.apple.com/documentation/foundation/nsxpcconnection
