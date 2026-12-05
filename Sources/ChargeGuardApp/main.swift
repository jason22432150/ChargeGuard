import Foundation
#if os(macOS)
import AppKit
import Combine
import SwiftUI
import ChargeGuardCore
import ChargeGuardMonitoring

// The executable's only noninteractive mode. No NSApplication, sensor reads,
// notification authorization, helper registration or control in this branch.
func selfCheck() -> Int32 {
    let bundle = Bundle.main
    let report: [String: Any] = [
        "schemaVersion": 1,
        "bundleIdentifier": bundle.bundleIdentifier ?? "",
        "agentBundle": bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true,
        "physicalControlAvailable": false,
        "monitoringConnected": false,
        "monitoringImplemented": true,
        "notificationDeliveryAvailable": false,
        "notificationAuthorizationRequestAvailable": false,
        "loginItemStatusInspectionImplemented": true,
        "loginItemMutationAvailable": false,
        "nativeLEDControlAvailable": false,
        "helperInstallationAvailable": false,
        "policySimulationOnly": true,
        "notificationSimulationOnly": true,
        "magSafeSimulationOnly": true,
        "supportedInterfaceLanguages": InterfaceLanguage.allCases.map(\.rawValue),
        "executionAuthorized": false
    ]
    do {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
        return 0
    } catch { return 1 }
}

struct ShellPanel: View {
    @ObservedObject var model: BatteryPresentationModel
    let openPreferences: () -> Void
    let quit: () -> Void

    private var statusText: String {
        if model.lifecycle == .failed { return tr("監測異常") }
        guard let value = model.presentation else { return tr("等待電池觀測") }
        switch value.phase {
        case .waiting: return tr("等待電池觀測")
        case .observed:
            if let percent = value.chargePercent { return "\(Int(percent.rounded(.down)))%" }
            return tr("電量無法取得")
        case .noBattery: return tr("無內建電池")
        case .unavailable: return tr("電池資料無法取得")
        case .stale: return tr("電池資料已過期")
        case .sleeping: return tr("休眠中")
        case .fault: return tr("監測異常")
        case .stopped: return tr("監測已停止")
        }
    }

    private var powerText: String {
        guard let value = model.presentation, value.phase == .observed else { return tr("未知") }
        switch value.powerSource {
        case .adapter?: return tr("外部電源")
        case .battery?: return tr("電池供電")
        default: return tr("未知")
        }
    }

    private var chargingText: String {
        guard let value = model.presentation, value.phase == .observed,
              let charging = value.isCharging else { return tr("未知") }
        return charging ? tr("充電中") : tr("未充電")
    }

    private var temperatureText: String {
        guard let value = model.presentation, value.phase == .observed,
              let temperature = value.temperatureCandidateCelsius else { return tr("無法取得") }
        return String(format: "%.1f°C", temperature)
    }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "shield")
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ChargeGuard").font(.headline)
                    Text(tr("開發預覽 · 唯讀介面")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text(tr("電池狀態")).font(.subheadline.weight(.semibold))
            Text(statusText).font(.title3.monospacedDigit())
            if let value = model.presentation, value.phase == .observed, let percent = value.chargePercent {
                ProgressView(value: percent, total: 100)
                    .accessibilityLabel(tr("電池電量"))
                    .accessibilityValue("\(Int(percent.rounded(.down)))%")
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text(tr("供電來源")); Text(powerText) }
                GridRow { Text(tr("充電狀態")); Text(chargingText) }
                GridRow { Text(tr("溫度候選值")); Text(temperatureText).monospacedDigit() }
            }
            .font(.callout)
            BatteryDetailPanel(value: model.presentation)
            Text(tr("溫度為未經實機驗證的診斷觀測值。充放電、熱保護與 MagSafe 控制尚未開放。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Button(tr("偏好設定…"), action: openPreferences)
                .keyboardShortcut(",", modifiers: .command)
            Divider()
            HStack {
                Spacer()
                Button(tr("結束 ChargeGuard"), action: quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(16)
        }
        .frame(width: 340, height: 500)
    }
}

// Main-thread ownership: one model for the app lifetime, independent of the panel.
final class ShellDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private var popover: NSPopover?
    private let model = BatteryPresentationModel()
    private let general = GeneralPreferencesModel()
    private let appearance = MenuBarAppearance()
    private let policyPreview = PolicyPreviewModel()
    private let notificationPreview = NotificationPreviewModel()
    private let magSafePreview = MagSafePreferenceModel()
    private var iconSubscription: AnyCancellable?
    private var preferencesWindow: NSWindow?
    private var visibilitySubscription: AnyCancellable?
    private var menuReady = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        let panel = NSPopover()
        panel.behavior = .transient
        panel.contentViewController = NSHostingController(rootView: ShellPanel(model: model, openPreferences: { [weak self] in
            self?.showPreferences()
        }, quit: {
            NSApplication.shared.terminate(nil)
        }))
        popover = panel

        guard let button = status.button else {
            NSApplication.shared.terminate(nil)
            return
        }
        button.imagePosition = .imageLeft
        iconSubscription = model.$presentation.combineLatest(appearance.$saved)
            .sink { [weak self] value, preferences in
                self?.renderIcon(MenuBarPresentation.describe(value, preferences: preferences.menuBar))
            }
        button.target = self
        button.action = #selector(togglePanel(_:))
        installMainMenu()
        visibilitySubscription = appearance.$saved.sink { [weak self] value in
            self?.applyVisibility(value.hideMenuBar)
        }
        _ = model.start()
        if !general.saved.introductionRead { showPreferences() }
    }

    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "ChargeGuard")
        let settings = NSMenuItem(title: tr("偏好設定…"), action: #selector(openPreferencesAction(_:)), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: tr("結束 ChargeGuard"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        NSApplication.shared.mainMenu = main
        menuReady = NSApplication.shared.mainMenu === main
    }

    private func ensurePreferencesWindow() -> NSWindow {
        if let preferencesWindow { return preferencesWindow }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = tr("ChargeGuard 偏好設定")
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView:
            TabView {
                GeneralPreferencesPanel(model: general).tabItem { Text(tr("一般與關於")) }
                ScrollView {
                    AppearancePreferencesPanel(appearance: appearance, quit: {
                        NSApplication.shared.terminate(nil)
                    })
                }.tabItem { Text(tr("外觀")) }
                PolicyPreviewPanel(model: policyPreview).tabItem { Text(tr("策略模擬")) }
                NotificationPreviewPanel(model: notificationPreview).tabItem { Text(tr("通知")) }
                MagSafePreferencesPanel(model: magSafePreview, policy: policyPreview).tabItem { Text("MagSafe") }
            }.frame(width: 480, height: 560))
        window.center()
        preferencesWindow = window
        return window
    }

    private func applyVisibility(_ requested: Bool) {
        guard let item else { return }
        // Restore the status item BEFORE removing the alternative entry.
        if !requested {
            item.isVisible = true
            appearance.recordVisibility(false)
            _ = NSApplication.shared.setActivationPolicy(.accessory)
            return
        }
        let window = ensurePreferencesWindow()
        let regular = NSApplication.shared.setActivationPolicy(.regular)
            && NSApplication.shared.activationPolicy() == .regular
        if regular && menuReady && window.contentViewController != nil {
            // Present the alternative before evaluating the final gate.
            popover?.close()
            NSApplication.shared.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        let hide = AppearanceVisibility.shouldHide(requested: requested,
            windowReady: window.contentViewController != nil && window.isVisible && !window.isMiniaturized,
            regularActivation: regular, menuReady: menuReady)
        item.isVisible = !hide
        appearance.recordVisibility(hide)
    }

    private func showPreferences() {
        popover?.close()
        let window = ensurePreferencesWindow()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func openPreferencesAction(_ sender: Any?) { showPreferences() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPreferences()
        return false
    }

    private func renderIcon(_ descriptor: MenuBarDescriptor) {
        guard let button = item?.button else { return }
        let rendered = MenuBarIconRenderer.image(for: descriptor)
        button.image = rendered
        var title = rendered == nil ? "CG" : ""
        if let text = descriptor.text { title += (title.isEmpty ? "" : " ") + text }
        // The renderer falls back to a text marker if its accessory symbol
        // cannot be resolved; state is also explicit in the accessibility label.
        if descriptor.indicator != .none && !MenuBarIconRenderer.hasAccessory(descriptor.indicator) {
            title += descriptor.indicator == .charging ? " ⚡︎" : " AC"
        }
        button.title = title
        switch descriptor.tone {
        case .system: button.contentTintColor = nil
        case .warning: button.contentTintColor = .systemOrange
        case .charging: button.contentTintColor = .systemGreen
        }
        let label = MenuBarIconRenderer.accessibilityLabel(for: descriptor)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    @objc private func togglePanel(_ sender: Any?) {
        guard let popover, let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            model.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        visibilitySubscription?.cancel()
        visibilitySubscription = nil
        preferencesWindow?.close()
        preferencesWindow = nil
        iconSubscription?.cancel()
        iconSubscription = nil
        model.stop()
        popover?.close()
        popover = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--self-check"] { exit(selfCheck()) }
guard arguments.isEmpty else {
    FileHandle.standardError.write(Data("Usage: chargeguard-app [--self-check]\n".utf8))
    exit(2)
}
let app = NSApplication.shared
let delegate = ShellDelegate()
app.delegate = delegate
_ = app.setActivationPolicy(.accessory)
withExtendedLifetime(delegate) { app.run() }
#else
FileHandle.standardError.write(Data("ChargeGuard GUI requires macOS.\n".utf8))
exit(2)
#endif
