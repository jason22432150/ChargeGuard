#if os(macOS)
import AppKit
import Combine
import ChargeGuardCore

final class MenuBarAppearance: ObservableObject {
    @Published private(set) var saved: AppearancePreferences
    @Published var draft: AppearancePreferences
    @Published private(set) var loadState: AppearanceLoadState
    @Published private(set) var errorMessage: String?
    @Published private(set) var actuallyHidden = false
    private let store: AppearancePreferencesStore

    init(store: AppearancePreferencesStore = .init()) {
        self.store = store
        let result = store.load()
        saved = result.preferences
        draft = result.preferences
        loadState = result.state
    }
    func discard() {
        draft = saved
        errorMessage = nil
    }
    func apply() {
        do {
            try store.save(draft)
            saved = draft
            loadState = .loaded
            errorMessage = nil
        } catch {
            errorMessage = tr("無法保存設定。若資料版本不相容，請先明確還原預設值。")
        }
    }
    func reset() {
        do {
            let defaults = try store.reset()
            draft = defaults
            saved = defaults
            loadState = .loaded
            errorMessage = nil
        } catch {
            errorMessage = tr("無法還原設定。")
        }
    }
    func recordVisibility(_ hidden: Bool) { actuallyHidden = hidden }
}

enum MenuBarIconRenderer {
    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    }
    private static func accessory(_ indicator: MenuBarPowerIndicator) -> NSImage? {
        switch indicator {
        case .none: return nil
        case .charging: return symbol("bolt.fill")
        case .externalPower: return symbol("powerplug")
        }
    }
    static func hasAccessory(_ indicator: MenuBarPowerIndicator) -> Bool {
        accessory(indicator) != nil
    }
    static func image(for descriptor: MenuBarDescriptor) -> NSImage? {
        let name: String
        switch descriptor.glyph {
        case .fixed: name = "shield"
        case .unknown: name = "questionmark.circle"
        case .empty: name = "battery.0"
        case .quarter: name = "battery.25"
        case .half: name = "battery.50"
        case .threeQuarters: name = "battery.75"
        case .full: name = "battery.100"
        }
        guard let base = symbol(name) ?? symbol("questionmark.circle") else { return nil }
        guard let mark = accessory(descriptor.indicator) else {
            base.isTemplate = true
            return base
        }
        let height = max(base.size.height, mark.size.height)
        let size = NSSize(width: base.size.width + 3 + mark.size.width, height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(x: 0, y: (height - base.size.height) / 2,
                                width: base.size.width, height: base.size.height))
            mark.draw(in: NSRect(x: base.size.width + 3, y: (height - mark.size.height) / 2,
                                width: mark.size.width, height: mark.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }
    static func accessibilityLabel(for descriptor: MenuBarDescriptor) -> String {
        let phase: String
        switch descriptor.phase {
        case .waiting: phase = tr("等待觀測")
        case .observed: phase = tr("電池觀測")
        case .noBattery: phase = tr("無內建電池")
        case .unavailable: phase = tr("資料無法取得")
        case .stale: phase = tr("資料已過期")
        case .sleeping: phase = tr("休眠中")
        case .fault: phase = tr("監測異常")
        case .stopped: phase = tr("監測已停止")
        }
        let indicator: String
        switch descriptor.indicator {
        case .none: indicator = ""
        case .charging: indicator = tr("，充電中")
        case .externalPower: indicator = tr("，外部供電")
        }
        let suffix = descriptor.text.map { "，" + $0 } ?? ""
        return "ChargeGuard — " + phase + suffix + indicator
    }
}
#endif
