# CG-P02-006 — 休眠及喚醒策略（純模擬）
前置 CI #10 (47328058914) success。
- SleepPolicy.advance(event,sample,memory,now) 純函式，無 AppKit/IOKit、電源寫入、阻止休眠、計時器或 background driver。SleepMemory 不支援 Decodable，session-local；caller 必須序列化事件、傳回 nextMemory。
- phase awake / preparing / asleep / awaitingFreshSample / clockFault。prepare 僅在 awake 或 awaitingFreshSample 評估；didSleep 清除正常 latch 與資料，保留 restorePending；asleep/preparing 忽略一般 sample，不發新控制。didWake 即使漏掉 sleep event 也使舊資料失效；等待新樣本期間的重複 wake 不重建 epoch。若漏掉 wake 事件則不能保證安全重新取樣。
- SleepSample generation + monotonic acquisition time，在取樣時標記，非到達時間；wake 加一 generation，拒絕舊 generation、早於 wake、未來、逆序、超過 60 秒、非 fresh 樣本。溫度樣本早於 wake 則移除，重新進入既有 thermal unavailable/cooldown；不使用診斷溫度。時計倒退、NaN、generation overflow 進鎖定 clockFault，不自動重置。相同時間樣本可被接受，並非防重放的硬體安全授權；generation/clock 由模擬呼叫者提供。
- prepare 的模擬優先順序：取消已擁有的主動放電（restoreAdapter，保留 thermal constraint）> enabled/資料/來源/電源 gate > thermal inhibit > critical SOC <=10% allowCharging > SOC >= upper inhibit > sleep inhibit mode > maintain no new intent。Maintain 不主動改變充電、並不保證在睡眠中維持上限。critical override 為本次暫定模擬決策，不覆蓋韌體。未知、拔電或 real 不發新的普通控制意圖；已有模擬放電可產生 restore request，即使睡眠前資料缺失；真實來源清除模擬 ownership。
- 睡眠期間不宣稱可持續監測或執行；若未完成復原，記憶保留到 fresh post-wake sample 再交回策略。復原確認與 timeout 尚需 P02-007 協調 RecoveryController；目前 observed adapter 恢復仍非 executor acknowledgement。沒有保證能在 OS 真實睡眠前完成操作。P01 NSWorkspace 監測未接入此 simulator，實體休眠/喚醒、合蓋、深度睡眠與完全關機仍待 P04/P05 實測。所有 executionAuthorized=false。
- 新增 11 XCTest 方法，涵蓋 maintain/stop、上限、critical/thermal、主動放電中斷、跨睡眠 memory、舊 epoch/時間、舊溫度、重複事件、睡眠期間禁止意圖、無效 clock、真實來源隔離。BAT-041–046 部分純策略，未完成 UI 或硬體。
