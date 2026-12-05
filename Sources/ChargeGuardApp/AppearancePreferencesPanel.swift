#if os(macOS)
import SwiftUI
import ChargeGuardCore

struct AppearancePreferencesPanel: View {
    @ObservedObject var appearance: MenuBarAppearance
    let quit: () -> Void
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("ChargeGuard 偏好設定")).font(.title2.weight(.semibold))
            Text(tr("外觀與啟動介面 · 不會變更充放電策略"))
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            Picker(tr("選單列圖示"), selection: $appearance.draft.menuBar.mode) {
                Text(tr("固定圖示")).tag(MenuBarMode.fixed)
                Text(tr("動態電池")).tag(MenuBarMode.dynamic)
                Text(tr("電池與百分比")).tag(MenuBarMode.percentage)
                Text(tr("電池與剩餘時間")).tag(MenuBarMode.remainingTime)
            }
            Toggle(tr("彩色狀態"), isOn: $appearance.draft.menuBar.colored)
            Toggle(tr("充電／外部電源指示"), isOn: $appearance.draft.menuBar.powerIndicator)
            Toggle(tr("隱藏選單列圖示（改用 Dock）"), isOn: $appearance.draft.hideMenuBar)
            Text(tr("隱藏時使用 Dock 與 App 選單重新開啟偏好設定。若無法建立替代入口，選單列圖示會保留。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if appearance.saved.hideMenuBar && !appearance.actuallyHidden {
                Text(tr("目前仍顯示選單列圖示：替代入口尚未就緒。")).font(.callout)
            }
            if appearance.loadState == .needsReset {
                Text(tr("原有設定格式無法讀取。已使用安全預設值，但未覆寫原資料；需明確還原才能重新保存。"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let error = appearance.errorMessage {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(tr("還原預設值…")) { confirmReset = true }
                Spacer()
                Button(tr("取消修改")) { appearance.discard() }
                Button(tr("套用")) { appearance.apply() }
                    .disabled(appearance.loadState == .needsReset || appearance.draft == appearance.saved)
                    .keyboardShortcut(.defaultAction)
            }
            HStack {
                Text(tr("開發版本 · 實體控制未開放"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tr("結束 ChargeGuard"), action: quit)
            }
        }
        .padding(20)
        .frame(width: 440)
        .alert(tr("還原外觀預設值？"), isPresented: $confirmReset) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("還原"), role: .destructive) { appearance.reset() }
        } message: {
            Text(tr("只覆寫 ChargeGuard 的外觀偏好設定，不修改電池控制或系統設定。"))
        }
    }
}
#endif
