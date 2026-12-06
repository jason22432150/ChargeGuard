# CG-P08-003 — 原始設定保存與安全復原
日期：2026-12-06。前置 CG-P08-002 commit a8848bf972cf3af069838295c52c1887fa4ba72e；CI #75 (47595668988) success。

## 1. 本任務範圍
新增 fixture-only 的 NativeRestorationCoordinator，建立原始設定 snapshot、狀態變更偵測及可驗證復原狀態機。所有操作都只接收測試注入的 mock state，沒有 PowerUI、SMC、IOKit writer、原生 preference 讀取/寫入或 Helper 安裝。
- 原始狀態精確保留 featureEnabled / targetPercent；nil 表示 preference key 原本不存在，不能把 absent 與 false 混為一談。
- Host binding 包含 model、architecture、OS version/build、firmware version；不包含序號、UUID、帳號或網路資訊。
- Snapshot 記錄 backend ID/revision、時間、原始設定及唯一 ID。
- Checkpoint 使用 canonical JSON + SHA-256 checksum、PrivateFileStorage、原子寫入、0600 檔案與 0700 目錄。
- checksum 只偵測意外損毀，不是簽章或防惡意竄改；目錄同 UID / cross-process 寫入風險仍未解決。

## 2. 狀態機
`captured -> applyPrepared -> applied -> restorePrepared -> restored`
任何 host、目前設定、apply readback、restore readback 或 observation 時間不一致，轉入 `conflict` 並要求人工審查。
- captured：已保存原始值，尚未提出套用意圖。
- applyPrepared：先持久化目標值及預期原始狀態，之後才可由未來 executor 執行。
- applied：只有讀回與目標完全一致才成立。
- restorePrepared：只有當前狀態仍與 ChargeGuard 最後成功套用的狀態相同，才允許提出恢復原始設定意圖。
- restored：讀回與原始狀態完全一致才成立。
- conflict：外部修改、host 變更、過期讀回或設定不符；禁止自動覆寫。
- 任意未完成狀態在 process restart 後一律 reviewRequired，不會自動 replay、apply 或 restore。必須人工確認實際系統狀態後才可在未來任務設計明確的 review resolution。
- 若使用者把設定改掉後又改回完全相同的值，單純值比較無法偵測 ABA；未來需研究是否有可信的原生 revision/notification，不能假裝現有 preference schema 提供它。

## 3. 外部修改保護
1. capture 時讀到原始設定。
2. prepareApply 前重新讀取並要求與原始設定一致；不一致即 conflict。
3. apply 後必須獨立 readback 與目標完全相同。
4. 控制期間可定期 observeCurrent；任何差異立即 conflict。
5. prepareRestore 前再次讀取；必須仍等於最後成功套用狀態。
6. restore 後讀回必須等於原始設定，包括 key absent / enabled false / target percent。
7. host model、architecture、OS build 或 firmware 任一不同即 conflict。
8. stale/unknown/invalid observation 不得當作成功，也不得以重試或忽略錯誤解鎖。

## 4. 已知限制與安全邊界
- 本次 original settings 是 fixture 輸入，不是透過 Apple PowerUIAgent 取得的真實值。
- 不讀取或保存任何真機 preference domain；不寫入任何系統設定。
- 不處理 Apple full-charge override、Optimized Battery Charging、電池實際充電行為或韌體延遲。
- 沒有跨程序鎖、簽章、可信 peer authentication 或 production helper 權限模型。
- Snapshot checksum 不是 authenticity。PrivateFileStorage 的同 UID 限制與現有 OperationJournal 相同。
- 重啟後 reviewRequired 是刻意的安全保守策略，不是自動恢復能力。
- 未完成實體控制安全 gate；production backend execute 仍一律拒絕。

## 5. 測試與 CI
新增 NativeRestorationCoordinatorTests，涵蓋：預設拒絕、完整 capture/apply/readback/restore、套用前外部變更、控制期間外部變更、host mismatch、apply/restore readback mismatch、restart review gate、stale observation、invalid clock、checkpoint corruption、schema version、隱私欄位排除及 preference state validation。
CI 將此測試與 OperationJournal / MockSystemHandover regression 一起執行；全部是 mock fixture，不是硬體驗收。

## 6. 下一步 CG-P08-004
設計並驗證 production XPC peer authentication、單一寫入者、跨程序 ownership、Helper lifecycle、crash recovery 及權限最小化。不得將目前 fixture-only coordinator 或 OperationJournal 視為 production security boundary。
