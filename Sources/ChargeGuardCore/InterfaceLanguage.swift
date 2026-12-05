import Foundation

public enum InterfaceLanguage: String, CaseIterable, Codable, Sendable {
    case traditional = "zh-Hant"
    case simplified = "zh-Hans"
    case english = "en"
    public var displayName: String {
        switch self {
        case .traditional: return "繁體中文"
        case .simplified: return "简体中文"
        case .english: return "English"
        }
    }
}
public enum InterfaceLanguageChoice: String, CaseIterable, Codable, Hashable, Sendable {
    case system, traditional, simplified, english
    public func resolve(preferredLanguages: [String]) -> InterfaceLanguage {
        switch self {
        case .traditional: return .traditional
        case .simplified: return .simplified
        case .english: return .english
        case .system:
            for raw in preferredLanguages.prefix(32) {
                let parts = raw.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
                guard let language = parts.first else { continue }
                if language == "en" { return .english }
                if language == "zh" {
                    if parts.contains("hant") { return .traditional }
                    if parts.contains("hans") { return .simplified }
                    if parts.contains("tw") || parts.contains("hk") || parts.contains("mo") { return .traditional }
                    return .simplified
                }
            }
            return .english
        }
    }
}
public struct GeneralPreferences: Codable, Equatable, Sendable {
    public var language: InterfaceLanguageChoice = .system
    public var introductionRead = false
    public init() {}
}
public enum GeneralLoadState: Equatable, Sendable { case defaults, loaded, needsReset }
public struct GeneralLoadResult: Equatable, Sendable {
    public let preferences: GeneralPreferences
    public let state: GeneralLoadState
}
public enum GeneralPreferenceError: Error { case needsReset, invalidEncoding }
public final class GeneralPreferencesStore {
    public static let key = "ChargeGuard.general.v1"
    private struct Record: Codable {
        let schemaVersion: Int
        let preferences: GeneralPreferences
    }
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func encode(_ p: GeneralPreferences) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(schemaVersion: 1, preferences: p))
        guard data.count <= 4096 else { throw GeneralPreferenceError.invalidEncoding }
        return data
    }
    public func load() -> GeneralLoadResult {
        guard let raw = defaults.object(forKey: Self.key) else { return .init(preferences: .init(), state: .defaults) }
        guard let data = raw as? Data, data.count <= 4096,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.schemaVersion == 1,
              let canonical = try? encode(record.preferences), canonical == data else {
            return .init(preferences: .init(), state: .needsReset)
        }
        return .init(preferences: record.preferences, state: .loaded)
    }
    public func save(_ p: GeneralPreferences) throws {
        guard load().state != .needsReset else { throw GeneralPreferenceError.needsReset }
        defaults.set(try encode(p), forKey: Self.key)
    }
    @discardableResult
    public func reset() throws -> GeneralPreferences {
        let p = GeneralPreferences()
        defaults.set(try encode(p), forKey: Self.key)
        return p
    }
}

// Fixed catalog, no resource-bundle lookup or locale-dependent format string.
// Values are substituted once; inserted arguments are not interpreted as templates.
public enum InterfaceStrings {
    private static let catalog: [String: (simplified: String, english: String)] = [
        "ChargeGuard 偏好設定": ("ChargeGuard 偏好设置", "ChargeGuard Settings"),
        "外觀與啟動介面 · 不會變更充放電策略": ("外观与启动界面 · 不会更改充放电策略", "Appearance and launch interface · Does not change charging policy"),
        "選單列圖示": ("菜单栏图标", "Menu bar icon"),
        "固定圖示": ("固定图标", "Fixed icon"),
        "動態電池": ("动态电池", "Dynamic battery"),
        "電池與百分比": ("电池与百分比", "Battery and percentage"),
        "電池與剩餘時間": ("电池与剩余时间", "Battery and estimated time"),
        "彩色狀態": ("彩色状态", "Colored status"),
        "充電／外部電源指示": ("充电／外部电源指示", "Charging / external power indicator"),
        "隱藏選單列圖示（改用 Dock）": ("隐藏菜单栏图标（改用 Dock）", "Hide menu bar icon (use Dock)"),
        "隱藏時使用 Dock 與 App 選單重新開啟偏好設定。若無法建立替代入口，選單列圖示會保留。": ("隐藏时使用 Dock 与 App 菜单重新打开偏好设置。若无法建立替代入口，菜单栏图标会保留。", "Use the Dock and app menu to reopen Settings. The menu bar icon stays visible if an alternative entry cannot be established."),
        "目前仍顯示選單列圖示：替代入口尚未就緒。": ("目前仍显示菜单栏图标：替代入口尚未就绪。", "The menu bar icon remains visible: the alternative entry is not ready."),
        "原有設定格式無法讀取。已使用安全預設值，但未覆寫原資料；需明確還原才能重新保存。": ("原有设置格式无法读取。已使用安全默认值，但未覆盖原数据；需明确还原才能重新保存。", "The stored settings cannot be read. Safe defaults are in use; reset explicitly before saving. Original data is preserved."),
        "還原預設值…": ("还原默认值…", "Reset defaults…"),
        "取消修改": ("取消修改", "Discard changes"),
        "套用": ("应用", "Apply"),
        "開發版本 · 實體控制未開放": ("开发版本 · 实体控制未开放", "Development build · Physical control unavailable"),
        "結束 ChargeGuard": ("退出 ChargeGuard", "Quit ChargeGuard"),
        "還原外觀預設值？": ("还原外观默认值？", "Reset appearance defaults?"),
        "取消": ("取消", "Cancel"),
        "還原": ("还原", "Reset"),
        "只覆寫 ChargeGuard 的外觀偏好設定，不修改電池控制或系統設定。": ("只覆盖 ChargeGuard 的外观偏好设置，不修改电池控制或系统设置。", "Only resets ChargeGuard appearance settings, not battery control or system settings."),
        "無法取得": ("无法获取", "Unavailable"),
        "良好": ("良好", "Good"),
        "普通": ("普通", "Fair"),
        "較差": ("较差", "Poor"),
        "{0} 小時 {1} 分鐘": ("{0} 小时 {1} 分钟", "{0} h {1} min"),
        "預估充滿：{0}": ("预计充满：{0}", "Estimated time to full: {0}"),
        "預估剩餘：{0}": ("预计剩余：{0}", "Estimated time remaining: {0}"),
        "外部供電，無剩餘時間估計": ("外部供电，无剩余时间估计", "External power; no time estimate"),
        "時間估計無法取得": ("时间估计无法获取", "Time estimate unavailable"),
        " · 未驗證診斷值": (" · 未验证诊断值", " · Unverified diagnostic value"),
        "系統健康狀態": ("系统健康状态", "System health status"),
        "macOS IOPS 回報的 Good / Fair / Poor，非最大容量百分比": ("macOS IOPS 报告的 Good / Fair / Poor，非最大容量百分比", "Good / Fair / Poor as reported by macOS IOPS, not maximum capacity percentage"),
        "詳細電池資訊": ("详细电池信息", "Battery details"),
        "IORegistry 診斷候選值 · 未經實機驗證": ("IORegistry 诊断候选值 · 未经实机验证", "IORegistry diagnostic candidates · Not physically verified"),
        "目前容量": ("当前容量", "Current capacity"),
        "設計容量": ("设计容量", "Design capacity"),
        "滿充容量": ("满充容量", "Full charge capacity"),
        "名目容量": ("标称容量", "Nominal capacity"),
        "容量健康估算": ("容量健康估算", "Estimated capacity health"),
        "循環次數": ("循环次数", "Cycle count"),
        "電池電壓": ("电池电压", "Battery voltage"),
        "電池電流": ("电池电流", "Battery current"),
        "電池功率估算": ("电池功率估算", "Estimated battery power"),
        "容量比例不等於系統最大容量；正功率為充電方向、負功率為放電方向，僅為電池估算，不代表整機耗電。缺值以 — 表示。": ("容量比例不等于系统最大容量；正功率为充电方向、负功率为放电方向，仅为电池估算，不代表整机耗电。缺值以 — 表示。", "The capacity ratio is not system maximum capacity. Positive power indicates charging, negative indicates discharge. This estimates battery power, not total Mac consumption. — means unavailable."),
        "無法保存 LED 模擬偏好。": ("无法保存 LED 模拟偏好。", "Cannot save LED preview preferences."),
        "無法還原 LED 模擬偏好。": ("无法还原 LED 模拟偏好。", "Cannot reset LED preview preferences."),
        "策略模擬或綠燈偏好未啟用": ("策略模拟或绿灯偏好未启用", "Policy simulation or green LED preference is disabled"),
        "需要明確模擬授權": ("需要明确模拟授权", "Explicit simulation opt-in required"),
        "非模擬資料": ("非模拟数据", "Not simulated data"),
        "休眠、控制異常、未供電或資料失效": ("休眠、控制异常、未供电或数据失效", "Sleeping, review required, disconnected or invalid data"),
        "測試接頭不支援或未知": ("测试接头不支持或未知", "Test connector unsupported or unknown"),
        "熱保護優先，保留系統燈號": ("热保护优先，保留系统灯号", "Thermal protection takes priority; leave LED system-managed"),
        "尚未達到設定上限": ("尚未达到设置上限", "Below configured upper limit"),
        "仍在充電，保留系統燈號": ("仍在充电，保留系统灯号", "Still charging; leave LED system-managed"),
        "已達上限且未充電，符合模擬綠燈偏好": ("已达上限且未充电，符合模拟绿灯偏好", "At or above limit and not charging; green preview eligible"),
        "MagSafe LED · 僅模擬": ("MagSafe LED · 仅模拟", "MagSafe LED · Simulation only"),
        "尚未實作真實 LED 讀寫。預覽不是目前燈號，亦不代表充滿或已恢復原廠設定。": ("尚未实现真实 LED 读写。预览不是当前灯号，也不代表充满或已恢复原厂设置。", "Real LED access is unavailable. The preview is not the actual LED, full charge, or confirmed system restoration."),
        "達到或超過上限時預覽綠燈": ("达到或超过上限时预览绿灯", "Preview green at or above upper limit"),
        "採用已保存的策略模擬上限：{0}%": ("采用已保存的策略模拟上限：{0}%", "Saved simulation upper limit: {0}%"),
        "策略模擬已啟用": ("策略模拟已启用", "Policy simulation enabled"),
        "策略模擬尚未啟用，請至策略模擬頁保存設定。": ("策略模拟尚未启用，请至策略模拟页保存设置。", "Policy simulation disabled. Save settings in Policy Simulation."),
        "策略頁有未保存修改；本頁不使用未保存的策略草稿。": ("策略页有未保存修改；本页不使用未保存的策略草稿。", "Unsaved policy changes are not used here."),
        "策略偏好格式不相容，目前使用停用的安全預設值。": ("策略偏好格式不兼容，目前使用停用的安全默认值。", "Incompatible policy settings; disabled safe defaults are in use."),
        "LED 偏好格式不相容，原資料保留；須確認還原後才能保存。": ("LED 偏好格式不兼容，原数据保留；须确认还原后才能保存。", "Incompatible LED preferences; original data preserved. Reset before saving."),
        "保存 LED 模擬設定": ("保存 LED 模拟设置", "Save LED preview"),
        "接頭測試情境（非偵測結果）": ("接头测试情景（非检测结果）", "Connector fixture (not detected)"),
        "模擬線材": ("模拟线材", "Simulated cable"),
        "未知": ("未知", "Unknown"),
        "未連接": ("未连接", "Disconnected"),
        "僅 MagSafe 2 / 3 具備本版模擬綠燈情境，並不代表實機相容。支援 MagSafe 的機型也可能使用 USB-C。": ("仅 MagSafe 2 / 3 具备本版模拟绿灯情景，并不代表实机兼容。支持 MagSafe 的机型也可能使用 USB-C。", "Only MagSafe 2 / 3 are included in green LED fixtures, not physically qualified. MagSafe-equipped Macs may use USB-C."),
        "模擬電量：{0}%": ("模拟电量：{0}%", "Simulated charge: {0}%"),
        "模擬供電": ("模拟供电", "Simulated power"),
        "正在充電": ("正在充电", "Charging"),
        "外部供電、未充電": ("外部供电、未充电", "External power, not charging"),
        "未接電源": ("未接电源", "Unplugged"),
        "觀測資料有效": ("观测数据有效", "Observation valid"),
        "系統休眠": ("系统休眠", "System asleep"),
        "控制需要檢查": ("控制需要检查", "Control requires review"),
        "模擬熱保護限制": ("模拟热保护限制", "Simulated thermal hold"),
        "模擬偏好：綠燈": ("模拟偏好：绿灯", "Preview preference: green"),
        "模擬偏好：系統管理": ("模拟偏好：系统管理", "Preview preference: system-managed"),
        "模擬設定無效，無法預覽": ("模拟设置无效，无法预览", "Invalid simulation settings; preview unavailable"),
        "啟用策略熱保護時，本版一律保留系統燈號，無法以單次模擬證明已解除熱限制。": ("启用策略热保护时，本版一律保留系统灯号，无法以单次模拟证明已解除热限制。", "Thermal-enabled profiles always leave the LED system-managed. A single fixture cannot establish that thermal restrictions have cleared."),
        "還原 LED 模擬偏好？": ("还原 LED 模拟偏好？", "Reset LED preview preferences?"),
        "只修改 LED 模擬偏好，不寫入 MagSafe 或其他設定。": ("只修改 LED 模拟偏好，不写入 MagSafe 或其他设置。", "Changes LED preview preferences only, not MagSafe or other settings."),
        "無法保存設定。若資料版本不相容，請先明確還原預設值。": ("无法保存设置。若数据版本不兼容，请先明确还原默认值。", "Cannot save settings. Reset explicitly if the data version is incompatible."),
        "無法還原設定。": ("无法还原设置。", "Cannot reset settings."),
        "等待觀測": ("等待观测", "Waiting for observation"),
        "電池觀測": ("电池观测", "Battery observation"),
        "無內建電池": ("无内置电池", "No internal battery"),
        "資料無法取得": ("数据无法获取", "Data unavailable"),
        "資料已過期": ("数据已过期", "Data expired"),
        "休眠中": ("休眠中", "Sleeping"),
        "監測異常": ("监测异常", "Monitoring error"),
        "監測已停止": ("监测已停止", "Monitoring stopped"),
        "，充電中": ("，充电中", ", charging"),
        "，外部供電": ("，外部供电", ", external power"),
        "無法保存通知模擬偏好。": ("无法保存通知模拟偏好。", "Cannot save notification preview preferences."),
        "無法還原通知模擬偏好。": ("无法还原通知模拟偏好。", "Cannot reset notification preview preferences."),
        "模擬時間超出範圍或無法評估，請重設測試時間軸。": ("模拟时间超出范围或无法评估，请重设测试时间轴。", "Simulation time is out of range or cannot be evaluated. Reset the timeline."),
        "請使用開發用 ChargeGuard.app 查詢，裸執行檔不支援。": ("请使用开发用 ChargeGuard.app 查询，裸可执行文件不支持。", "Use the development ChargeGuard.app bundle to query permissions."),
        "權限查詢未及時回應，請重新查詢。": ("权限查询未及时响应，请重新查询。", "Permission query timed out. Try again."),
        "控制需要人工檢查": ("控制需要人工检查", "Control requires manual review"),
        "嚴重低電量": ("严重低电量", "Critical battery"),
        "Helper 無法使用": ("Helper 无法使用", "Helper unavailable"),
        "充電過熱": ("充电过热", "Overheating while charging"),
        "放電過熱": ("放电过热", "Overheating while discharging"),
        "電池過熱": ("电池过热", "Battery overheating"),
        "溫度資料無法取得": ("温度数据无法获取", "Temperature unavailable"),
        "低電量": ("低电量", "Low battery"),
        "已驗證降溫恢復（模擬事件）": ("已验证降温恢复（模拟事件）", "Verified cooldown recovery (fixture)"),
        "可預覽": ("可预览", "Preview eligible"),
        "通知模擬關閉": ("通知模拟关闭", "Notification preview disabled"),
        "分類關閉": ("分类关闭", "Category disabled"),
        "今日靜音": ("今日静音", "Muted today"),
        "重複事件抑制": ("重复事件抑制", "Duplicate suppressed"),
        "通知間隔限制": ("通知间隔限制", "Rate limited"),
        "時間異常": ("时间异常", "Clock error"),
        "尚未決定": ("尚未决定", "Not determined"),
        "未允許": ("未允许", "Denied"),
        "已授權": ("已授权", "Authorized"),
        "暫時授權": ("临时授权", "Provisional"),
        "通知設定 · 僅模擬": ("通知设置 · 仅模拟", "Notifications · Simulation only"),
        "通知偏好不會解除熱保護、改變電池控制，也不會發送 macOS 通知。": ("通知偏好不会解除热保护、改变电池控制，也不会发送 macOS 通知。", "Notification preferences do not lift thermal protection, change battery control or deliver macOS notifications."),
        "啟用通知模擬": ("启用通知模拟", "Enable notification simulation"),
        "過熱及降溫提醒": ("过热及降温提醒", "Overheat and cooldown reminders"),
        "一般低電量提醒": ("一般低电量提醒", "Low battery reminders"),
        "嚴重低電量及控制異常不受分類開關或過熱靜音影響；總開關仍會停止所有通知預覽。": ("严重低电量及控制异常不受分类开关或过热静音影响；总开关仍会停止所有通知预览。", "Critical battery and control review bypass category switches and thermal mute. The master switch still disables all previews."),
        "設定格式不相容，原資料保留；須確認還原後才能保存。": ("设置格式不兼容，原数据保留；须确认还原后才能保存。", "Incompatible settings; original data preserved. Confirm reset before saving."),
        "保存模擬設定": ("保存模拟设置", "Save simulation settings"),
        "macOS 通知授權（唯讀）": ("macOS 通知授权（只读）", "macOS notification permission (read-only)"),
        "查詢中…": ("查询中…", "Checking…"),
        "查詢目前權限": ("查询当前权限", "Check current permission"),
        "上次查詢：{0}": ("上次查询：{0}", "Last query: {0}"),
        "提示：{0}；音效：{1}": ("提示：{0}；音效：{1}", "Alerts: {0}; sounds: {1}"),
        "開啟": ("开启", "On"),
        "關閉": ("关闭", "Off"),
        "尚未取得權限狀態": ("尚未获取权限状态", "Permission not yet checked"),
        "即使系統已授權，本版本仍不具備通知發送功能。": ("即使系统已授权，本版本仍不具备通知发送功能。", "This version cannot deliver notifications even if permission is granted."),
        "通知測試時間軸（固定 UTC，非今天實際日期）": ("通知测试时间轴（固定 UTC，非今天实际日期）", "Test timeline (fixed UTC, not today's date)"),
        "模擬事件": ("模拟事件", "Simulated event"),
        "同時加入嚴重低電量": ("同时加入严重低电量", "Include critical battery"),
        "測試通知": ("测试通知", "Test preview"),
        "模擬今日靜音": ("模拟今日静音", "Simulate mute today"),
        "下一日": ("下一日", "Next day"),
        "+30 秒": ("+30 秒", "+30 s"),
        "+300 秒": ("+300 秒", "+300 s"),
        "重設時間軸": ("重置时间轴", "Reset timeline"),
        "模擬靜音至：{0}": ("模拟静音至：{0}", "Simulated mute until: {0}"),
        "未靜音": ("未静音", "Not muted"),
        "上次測試結果（使用當時的草稿）": ("上次测试结果（使用当时的草稿）", "Last test result (draft at test time)"),
        "時間軸、靜音與測試歷史僅在本次 App 工作階段有效，不是實際系統通知。": ("时间轴、静音与测试历史仅在本次 App 会话有效，不是实际系统通知。", "Timeline, mute and history are session-only fixtures, not real notifications."),
        "還原通知模擬設定？": ("还原通知模拟设置？", "Reset notification simulation settings?"),
        "只重設通知模擬偏好及測試時間軸，不修改 macOS 權限或其他設定。": ("只重置通知模拟偏好及测试时间轴，不修改 macOS 权限或其他设置。", "Resets notification preferences and the test timeline only, not macOS permissions or other settings."),
        "無法保存模擬偏好，請確認範圍與設定版本。": ("无法保存模拟偏好，请确认范围与设置版本。", "Cannot save simulation preferences. Check ranges and version."),
        "無法還原模擬偏好。": ("无法还原模拟偏好。", "Cannot reset simulation preferences."),
        "無新操作意圖": ("无新操作意图", "No new operation intent"),
        "允許充電": ("允许充电", "Allow charging"),
        "禁止充電": ("禁止充电", "Inhibit charging"),
        "主動放電": ("主动放电", "Force discharge"),
        "恢復外部供電": ("恢复外部供电", "Restore external power"),
        "充放電策略 · 僅模擬": ("充放电策略 · 仅模拟", "Charging policy · Simulation only"),
        "所有設定與預覽僅供模擬；實體充放電控制尚未開放。保存不會執行任何操作。": ("所有设置与预览仅供模拟；实体充放电控制尚未开放。保存不会执行任何操作。", "All settings are simulation-only. Physical charging control is unavailable. Saving does not execute operations."),
        "啟用策略模擬": ("启用策略模拟", "Enable policy simulation"),
        "充電下限：{0}%": ("充电下限：{0}%", "Lower limit: {0}%"),
        "充電下限": ("充电下限", "Lower limit"),
        "充電上限：{0}%": ("充电上限：{0}%", "Upper limit: {0}%"),
        "充電上限": ("充电上限", "Upper limit"),
        "充電區間：{0}%–{1}%": ("充电区间：{0}%–{1}%", "Charge range: {0}%–{1}%"),
        "下限必須小於上限": ("下限必须小于上限", "Lower limit must be below upper limit"),
        "高於上限時模擬主動放電": ("高于上限时模拟主动放电", "Simulate forced discharge above upper limit"),
        "休眠前模擬停止充電": ("休眠前模拟停止充电", "Simulate inhibiting charge before sleep"),
        "模擬熱保護": ("模拟热保护", "Simulate thermal protection"),
        "最高溫度：{0}°C": ("最高温度：{0}°C", "Maximum temperature: {0}°C"),
        "降溫差值：{0}°C": ("降温差值：{0}°C", "Recovery hysteresis: {0}°C"),
        "恢復等待：{0} 秒": ("恢复等待：{0} 秒", "Cooldown dwell: {0} s"),
        "恢復門檻：{0}°C；需持續符合降溫條件，非單次測量。": ("恢复门槛：{0}°C；需持续符合降温条件，非单次测量。", "Recovery threshold: {0}°C; sustained cooling is required, not a single reading."),
        "測試情境（非目前電池資料）": ("测试情景（非当前电池数据）", "Test fixture (not current battery data)"),
        "模擬階段": ("模拟阶段", "Simulated phase"),
        "正常使用": ("正常使用", "Awake"),
        "準備休眠": ("准备休眠", "Preparing for sleep"),
        "提供模擬溫度": ("提供模拟温度", "Provide simulated temperature"),
        "模擬溫度：{0}°C": ("模拟温度：{0}°C", "Simulated temperature: {0}°C"),
        "預期意圖：{0}": ("预期意图：{0}", "Expected intent: {0}"),
        "原因：{0}": ("原因：{0}", "Reason code: {0}"),
        "模擬熱限制：禁止充電": ("模拟热限制：禁止充电", "Simulated thermal hold: inhibit charging"),
        "無本次熱限制": ("无本次热限制", "No thermal hold in this fixture"),
        "設定無效，無法預覽": ("设置无效，无法预览", "Invalid settings; preview unavailable"),
        "單次無歷史模擬，不代表已完成降溫、恢復供電或硬體操作。每次評估不保留控制權。": ("单次无历史模拟，不代表已完成降温、恢复供电或硬件操作。每次评估不保留控制权。", "A single stateless fixture does not prove cooldown, adapter restoration or hardware execution. Evaluations do not retain control ownership."),
        "設定格式不相容，原資料保留，請確認還原後再保存。": ("设置格式不兼容，原数据保留，请确认还原后再保存。", "Incompatible settings; original data preserved. Confirm reset before saving."),
        "還原模擬設定？": ("还原模拟设置？", "Reset simulation settings?"),
        "只重設模擬策略偏好，不改變真實充電或外觀。": ("只重置模拟策略偏好，不改变真实充电或外观。", "Resets simulation policy only, not real charging or appearance."),
        "等待電池觀測": ("等待电池观测", "Waiting for battery observation"),
        "電量無法取得": ("电量无法获取", "Charge level unavailable"),
        "電池資料無法取得": ("电池数据无法获取", "Battery data unavailable"),
        "電池資料已過期": ("电池数据已过期", "Battery data expired"),
        "外部電源": ("外部电源", "External power"),
        "電池供電": ("电池供电", "Battery power"),
        "充電中": ("充电中", "Charging"),
        "未充電": ("未充电", "Not charging"),
        "開發預覽 · 唯讀介面": ("开发预览 · 只读界面", "Development preview · Read-only"),
        "電池狀態": ("电池状态", "Battery status"),
        "電池電量": ("电池电量", "Battery charge"),
        "供電來源": ("供电来源", "Power source"),
        "充電狀態": ("充电状态", "Charging state"),
        "溫度候選值": ("温度候选值", "Temperature candidate"),
        "溫度為未經實機驗證的診斷觀測值。充放電、熱保護與 MagSafe 控制尚未開放。": ("温度为未经实机验证的诊断观测值。充放电、热保护与 MagSafe 控制尚未开放。", "Temperature is an unverified diagnostic observation. Charging, thermal protection and MagSafe control are unavailable."),
        "偏好設定…": ("偏好设置…", "Settings…"),
        "外觀": ("外观", "Appearance"),
        "策略模擬": ("策略模拟", "Policy Simulation"),
        "通知": ("通知", "Notifications"),
        "一般與關於": ("常规与关于", "General & About"),
        "歡迎使用 ChargeGuard": ("欢迎使用 ChargeGuard", "Welcome to ChargeGuard"),
        "這是開發預覽。選單列顯示唯讀電池資料；策略、通知與 MagSafe 設定僅供模擬。": ("这是开发预览。菜单栏显示只读电池数据；策略、通知与 MagSafe 设置仅供模拟。", "This is a development preview. The menu bar shows read-only battery data; policy, notifications and MagSafe settings are simulation-only."),
        "不會安裝 Helper、修改充電或發送通知。溫度與容量診斷值尚未經實機驗證。": ("不会安装 Helper、修改充电或发送通知。温度与容量诊断值尚未经实机验证。", "No helper installation, charging changes or notification delivery. Temperature and capacity diagnostics are not physically verified."),
        "介面語言": ("界面语言", "Interface language"),
        "跟隨系統": ("跟随系统", "Follow system"),
        "目前語言：{0}": ("当前语言：{0}", "Current language: {0}"),
        "保存語言": ("保存语言", "Save language"),
        "語言將在下次手動啟動 App 時生效。": ("语言将在下次手动启动 App 时生效。", "Language changes take effect the next time you manually launch the app."),
        "已閱讀使用說明": ("已阅读使用说明", "I have read the introduction"),
        "版本：{0}（{1}）": ("版本：{0}（{1}）", "Version: {0} ({1})"),
        "開發版本，尚未簽署正式發行版或完成實機驗收。": ("开发版本，尚未签署正式发行版或完成实机验收。", "Development build; distribution signing and physical acceptance are pending."),
        "設定格式不相容，原資料保留；請還原一般設定。": ("设置格式不兼容，原数据保留；请还原常规设置。", "Incompatible settings; original data preserved. Reset general settings."),
        "還原一般設定？": ("还原常规设置？", "Reset general settings?"),
        "只重設語言與引導狀態，不修改其他偏好。": ("只重置语言与引导状态，不修改其他偏好。", "Resets language and introduction status only."),
        "無法保存一般設定。": ("无法保存常规设置。", "Cannot save general settings."),
        "尚未查詢登入項目": ("尚未查询登录项", "Login item not checked"),
        "尚未註冊登入項目": ("尚未注册登录项", "Login item not registered"),
        "需要系統核准": ("需要系统批准", "System approval required"),
        "系統回報已啟用": ("系统报告已启用", "System reports enabled"),
        "系統找不到登入項目": ("系统找不到登录项", "Login item not found"),
        "登入自動啟動（唯讀）": ("登录自动启动（只读）", "Launch at login (read-only)"),
        "查詢登入項目狀態": ("查询登录项状态", "Check login item status"),
        "登入項目狀態不代表已驗證登入啟動；本版本不會註冊或移除登入項目。": ("登录项状态不代表已验证登录启动；本版本不会注册或移除登录项。", "Login item status is not verified launch behavior. This version does not register or remove login items."),
        "正式啟用需確認簽署身分、安裝位置及使用者同意。": ("正式启用需确认签名身份、安装位置及用户同意。", "Enabling requires confirmed signing identity, installation location and user consent."),
        "若需變更通知權限，請由使用者在 macOS 系統設定的通知頁面操作。": ("若需更改通知权限，请由用户在 macOS 系统设置的通知页面操作。", "To change notification permissions, use Notifications in macOS System Settings."),
        "本版本只查詢通知授權，不會請求權限。正式授權請求需確認發行身分及使用者同意。": ("本版本只查询通知授权，不会请求权限。正式授权请求需确认发行身份及用户同意。", "This version only checks notification permission. Requests require confirmed distribution identity and user consent."),
    ]
    public static var keys: Set<String> { Set(catalog.keys) }
    public static func text(_ key: String, language: InterfaceLanguage, arguments: [String] = []) -> String {
        let entry = catalog[key]
        let pattern: String
        switch language {
        case .traditional: pattern = key
        case .simplified: pattern = entry?.simplified ?? key
        case .english: pattern = entry?.english ?? key
        }
        var output = ""
        var cursor = pattern.startIndex
        while cursor < pattern.endIndex {
            if pattern[cursor] == "{",
               let close = pattern[cursor...].firstIndex(of: "}"),
               let index = Int(pattern[pattern.index(after: cursor)..<close]),
               arguments.indices.contains(index) {
                output += arguments[index]
                cursor = pattern.index(after: close)
            } else {
                output.append(pattern[cursor])
                cursor = pattern.index(after: cursor)
            }
        }
        return output
    }
}
