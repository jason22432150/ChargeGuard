#if os(macOS)
import Foundation
import SwiftUI
import ChargeGuardCore
import ChargeGuardMonitoring

// A stable language for this process. No global AppleLanguages mutation.
// Lazy initialization occurs on the GUI path, not the noninteractive check.
enum AppLanguage {
    static let current = GeneralPreferencesStore().load().preferences.language.resolve(
        preferredLanguages: Locale.preferredLanguages)
}
func tr(_ key: String, _ arguments: String...) -> String {
    InterfaceStrings.text(key, language: AppLanguage.current, arguments: arguments)
}

final class GeneralPreferencesModel: ObservableObject {
    @Published private(set) var saved: GeneralPreferences
    @Published var language: InterfaceLanguageChoice
    @Published private(set) var state: GeneralLoadState
    @Published private(set) var error: String?
    private let store = GeneralPreferencesStore()
    init() {
        let result = store.load()
        saved = result.preferences
        language = result.preferences.language
        state = result.state
    }
    private func save(_ value: GeneralPreferences) {
        do {
            try store.save(value)
            saved = value
            state = .loaded
            error = nil
        } catch { self.error = tr("無法保存一般設定。") }
    }
    func saveLanguage() {
        var p = saved
        p.language = language
        save(p)
    }
    func acknowledge() {
        var p = saved
        p.introductionRead = true
        save(p)
    }
    func reset() {
        do {
            let p = try store.reset()
            saved = p
            language = p.language
            state = .loaded
            error = nil
        } catch { self.error = tr("無法保存一般設定。") }
    }
}
struct GeneralPreferencesPanel: View {
    @ObservedObject var model: GeneralPreferencesModel
    @State private var confirmReset = false
    @State private var loginStatus: LoginItemStatusReport?

    private func loginName(_ state: LoginItemObservation) -> String {
        switch state {
        case .notQueried: return tr("尚未查詢登入項目")
        case .unsupportedContext: return tr("請使用開發用 ChargeGuard.app 查詢，裸執行檔不支援。")
        case .notRegistered: return tr("尚未註冊登入項目")
        case .requiresApproval: return tr("需要系統核准")
        case .enabled: return tr("系統回報已啟用")
        case .notFound: return tr("系統找不到登入項目")
        case .unknown: return tr("未知")
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("歡迎使用 ChargeGuard")).font(.title2.weight(.semibold))
                Text(tr("這是開發預覽。選單列顯示唯讀電池資料；策略、通知與 MagSafe 設定僅供模擬。"))
                Text(tr("不會安裝 Helper、修改充電或發送通知。溫度與容量診斷值尚未經實機驗證。"))
                    .foregroundStyle(.secondary)
                Button(tr("已閱讀使用說明")) { model.acknowledge() }
                    .disabled(model.saved.introductionRead || model.state == .needsReset)
                Divider()
                Picker(tr("介面語言"), selection: $model.language) {
                    Text(tr("跟隨系統")).tag(InterfaceLanguageChoice.system)
                    Text("繁體中文").tag(InterfaceLanguageChoice.traditional)
                    Text("简体中文").tag(InterfaceLanguageChoice.simplified)
                    Text("English").tag(InterfaceLanguageChoice.english)
                }
                Text(tr("目前語言：{0}", AppLanguage.current.displayName)).font(.callout)
                Button(tr("保存語言")) { model.saveLanguage() }
                    .disabled(model.language == model.saved.language || model.state == .needsReset)
                Text(tr("語言將在下次手動啟動 App 時生效。")).font(.caption)
                if model.state == .needsReset {
                    Text(tr("設定格式不相容，原資料保留；請還原一般設定。")).font(.callout)
                }
                if let error = model.error { Text(error).font(.callout) }
                Button(tr("還原預設值…")) { confirmReset = true }
                Divider()
                Text(tr("登入自動啟動（唯讀）")).font(.headline)
                Button(tr("查詢登入項目狀態")) {
                    loginStatus = LoginItemStatusReader.inspect(
                        context: .init(bundle: .main), explicitUserAction: true)
                }
                Text(tr("上次查詢：{0}", loginName(loginStatus?.observation ?? .notQueried)))
                    .font(.callout)
                Text(tr("登入項目狀態不代表已驗證登入啟動；本版本不會註冊或移除登入項目。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(tr("正式啟用需確認簽署身分、安裝位置及使用者同意。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Text(tr("版本：{0}（{1}）",
                    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
                    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))
                    .font(.headline)
                Text(tr("開發版本，尚未簽署正式發行版或完成實機驗收。")).font(.caption)
            }.padding(20)
        }
        .alert(tr("還原一般設定？"), isPresented: $confirmReset) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("還原"), role: .destructive) { model.reset() }
        } message: { Text(tr("只重設語言與引導狀態，不修改其他偏好。")) }
    }
}
#endif
