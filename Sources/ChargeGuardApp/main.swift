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
    @ObservedObject var appearance: MenuBarAppearance
    let quit: () -> Void

    private var statusText: String {
        if model.lifecycle == .failed { return "監測異常" }
        guard let value = model.presentation else { return "等待電池觀測" }
        switch value.phase {
        case .waiting: return "等待電池觀測"
        case .observed:
            if let percent = value.chargePercent { return "\(Int(percent.rounded(.down)))%" }
            return "電量無法取得"
        case .noBattery: return "無內建電池"
        case .unavailable: return "電池資料無法取得"
        case .stale: return "電池資料已過期"
        case .sleeping: return "休眠中"
        case .fault: return "監測異常"
        case .stopped: return "監測已停止"
        }
    }

    private var powerText: String {
        guard let value = model.presentation, value.phase == .observed else { return "未知" }
        switch value.powerSource {
        case .adapter?: return "外部電源"
        case .battery?: return "電池供電"
        default: return "未知"
        }
    }

    private var chargingText: String {
        guard let value = model.presentation, value.phase == .observed,
              let charging = value.isCharging else { return "未知" }
        return charging ? "充電中" : "未充電"
    }

    private var temperatureText: String {
        guard let value = model.presentation, value.phase == .observed,
              let temperature = value.temperatureCandidateCelsius else { return "無法取得" }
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
                    Text("開發預覽 · 唯讀介面").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("電池狀態").font(.subheadline.weight(.semibold))
            Text(statusText).font(.title3.monospacedDigit())
            if let value = model.presentation, value.phase == .observed, let percent = value.chargePercent {
                ProgressView(value: percent, total: 100)
                    .accessibilityLabel("電池電量")
                    .accessibilityValue("\(Int(percent.rounded(.down)))%")
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("供電來源"); Text(powerText) }
                GridRow { Text("充電狀態"); Text(chargingText) }
                GridRow { Text("溫度候選值"); Text(temperatureText).monospacedDigit() }
            }
            .font(.callout)
            BatteryDetailPanel(value: model.presentation)
            Text("溫度為未經實機驗證的診斷觀測值。充放電、熱保護與 MagSafe 控制尚未開放。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Picker("選單列圖示", selection: $appearance.preferences.mode) {
                Text("固定圖示").tag(MenuBarMode.fixed)
                Text("動態電池").tag(MenuBarMode.dynamic)
                Text("電池與百分比").tag(MenuBarMode.percentage)
                Text("電池與剩餘時間").tag(MenuBarMode.remainingTime)
            }
            Toggle("彩色狀態", isOn: $appearance.preferences.colored)
            Toggle("充電／外部電源指示", isOn: $appearance.preferences.powerIndicator)
            Text("顯示設定僅保留至本次 App 結束。剩餘時間為系統觀測估計值。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("結束 ChargeGuard", action: quit)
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
    private let appearance = MenuBarAppearance()
    private var iconSubscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        let panel = NSPopover()
        panel.behavior = .transient
        panel.contentViewController = NSHostingController(rootView: ShellPanel(model: model, appearance: appearance, quit: {
            NSApplication.shared.terminate(nil)
        }))
        popover = panel

        guard let button = status.button else {
            NSApplication.shared.terminate(nil)
            return
        }
        button.imagePosition = .imageLeft
        iconSubscription = model.$presentation.combineLatest(appearance.$preferences)
            .sink { [weak self] value, preferences in
                self?.renderIcon(MenuBarPresentation.describe(value, preferences: preferences))
            }
        button.target = self
        button.action = #selector(togglePanel(_:))
        _ = model.start()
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
