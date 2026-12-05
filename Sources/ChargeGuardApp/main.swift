import Foundation
#if os(macOS)
import AppKit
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
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "battery.100")
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ChargeGuard").font(.headline)
                    Text("開發預覽 · 唯讀介面").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("電池狀態").font(.subheadline.weight(.semibold))
            Text("尚未連接即時監測")
                .font(.title3)
            Text("目前僅提供選單列介面骨架。充放電、熱保護與 MagSafe 控制尚未開放。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("結束 ChargeGuard", action: quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

// All AppKit interactions occur on the main thread. No monitor or background
// service is started by this shell. P06-002 will own that lifecycle.
final class ShellDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private var popover: NSPopover?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        let panel = NSPopover()
        panel.behavior = .transient
        panel.contentViewController = NSHostingController(rootView: ShellPanel(quit: {
            NSApplication.shared.terminate(nil)
        }))
        popover = panel

        guard let button = status.button else {
            NSApplication.shared.terminate(nil)
            return
        }
        let image = NSImage(systemSymbolName: "battery.100", accessibilityDescription: "ChargeGuard")
        image?.isTemplate = true
        button.image = image
        if image == nil { button.title = "CG" }
        button.toolTip = "ChargeGuard — 開發預覽"
        button.setAccessibilityLabel("ChargeGuard")
        button.target = self
        button.action = #selector(togglePanel(_:))
    }

    @objc private func togglePanel(_ sender: Any?) {
        guard let popover, let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
