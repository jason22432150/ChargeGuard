#if os(macOS)
import SwiftUI
import ChargeGuardCore

final class MagSafePreferenceModel: ObservableObject {
    @Published private(set) var saved: MagSafePreviewPreferences
    @Published var draft: MagSafePreviewPreferences
    @Published private(set) var state: MagSafePreviewLoadState
    @Published private(set) var error: String?
    private let store: MagSafePreviewStore

    init(store: MagSafePreviewStore = .init()) {
        self.store = store
        let result = store.load()
        saved = result.preferences
        draft = result.preferences
        state = result.state
    }
    func discard() { draft = saved; error = nil }
    func apply() {
        do {
            try store.save(draft)
            saved = draft
            state = .loaded
            error = nil
        } catch { self.error = tr("無法保存 LED 模擬偏好。") }
    }
    func reset() {
        do {
            let p = try store.reset()
            saved = p
            draft = p
            state = .loaded
            error = nil
        } catch { self.error = tr("無法還原 LED 模擬偏好。") }
    }
}

struct MagSafePreferencesPanel: View {
    @ObservedObject var model: MagSafePreferenceModel
    @ObservedObject var policy: PolicyPreviewModel
    @State private var fixture = MagSafePreferenceFixture()
    @State private var confirmReset = false

    private var result: MagSafePreviewReport? {
        try? MagSafePreferenceEvaluator.evaluate(model.draft, policy: policy.saved,
            fixture: fixture, simulationAllowed: true)
    }
    private func reasonText(_ reason: MagSafePreviewReason) -> String {
        switch reason {
        case .previewDisabled: return tr("策略模擬或綠燈偏好未啟用")
        case .simulationRequired: return tr("需要明確模擬授權")
        case .foreignSource: return tr("非模擬資料")
        case .unsafeOrUnknownState: return tr("休眠、控制異常、未供電或資料失效")
        case .cableUnsupported: return tr("測試接頭不支援或未知")
        case .protectionActive: return tr("熱保護優先，保留系統燈號")
        case .belowLimit: return tr("尚未達到設定上限")
        case .charging: return tr("仍在充電，保留系統燈號")
        case .greenRequested: return tr("已達上限且未充電，符合模擬綠燈偏好")
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("MagSafe LED · 僅模擬")).font(.title2.weight(.semibold))
                Text(tr("尚未實作真實 LED 讀寫。預覽不是目前燈號，亦不代表充滿或已恢復原廠設定。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(tr("達到或超過上限時預覽綠燈"), isOn: $model.draft.greenAtOrAboveLimit)
                Text(tr("採用已保存的策略模擬上限：{0}%", String(policy.saved.upper)))
                    .font(.callout)
                Text(policy.saved.previewEnabled ? tr("策略模擬已啟用") : tr("策略模擬尚未啟用，請至策略模擬頁保存設定。"))
                    .font(.caption).foregroundStyle(.secondary)
                if policy.draft != policy.saved {
                    Text(tr("策略頁有未保存修改；本頁不使用未保存的策略草稿。")).font(.caption)
                }
                if policy.state == .needsReset {
                    Text(tr("策略偏好格式不相容，目前使用停用的安全預設值。")).font(.caption)
                }
                if model.state == .needsReset {
                    Text(tr("LED 偏好格式不相容，原資料保留；須確認還原後才能保存。")).font(.callout)
                }
                HStack {
                    Button(tr("還原預設值…")) { confirmReset = true }
                    Spacer()
                    Button(tr("取消修改")) { model.discard() }
                    Button(tr("保存 LED 模擬設定")) { model.apply() }
                        .disabled(model.state == .needsReset || model.draft == model.saved)
                }
                if let error = model.error { Text(error).font(.callout) }
                Divider()
                Text(tr("接頭測試情境（非偵測結果）")).font(.headline)
                Picker(tr("模擬線材"), selection: $fixture.cable) {
                    Text(tr("未知")).tag(MagSafeFixtureCable.unknown)
                    Text("MagSafe 1").tag(MagSafeFixtureCable.original)
                    Text("MagSafe 2").tag(MagSafeFixtureCable.magSafe2)
                    Text("MagSafe 3").tag(MagSafeFixtureCable.magSafe3)
                    Text("USB-C").tag(MagSafeFixtureCable.usbC)
                    Text(tr("未連接")).tag(MagSafeFixtureCable.disconnected)
                }
                Text(tr("僅 MagSafe 2 / 3 具備本版模擬綠燈情境，並不代表實機相容。支援 MagSafe 的機型也可能使用 USB-C。"))
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(tr("模擬電量：{0}%", String(fixture.percent)), value: $fixture.percent, in: 0...100)
                Picker(tr("模擬供電"), selection: $fixture.power) {
                    Text(tr("正在充電")).tag(PolicyPreviewPower.charging)
                    Text(tr("外部供電、未充電")).tag(PolicyPreviewPower.adapterHolding)
                    Text(tr("未接電源")).tag(PolicyPreviewPower.disconnected)
                }
                Toggle(tr("觀測資料有效"), isOn: $fixture.fresh)
                Toggle(tr("系統休眠"), isOn: $fixture.sleeping)
                Toggle(tr("控制需要檢查"), isOn: $fixture.reviewRequired)
                Toggle(tr("模擬熱保護限制"), isOn: $fixture.thermalHold)
                Divider()
                if let result {
                    HStack {
                        if result.desiredLED == .green {
                            Circle().fill(Color.green).frame(width: 12, height: 12).accessibilityHidden(true)
                            Text(tr("模擬偏好：綠燈")).font(.headline)
                        } else {
                            Image(systemName: "shield").accessibilityHidden(true)
                            Text(tr("模擬偏好：系統管理")).font(.headline)
                        }
                    }
                    Text(reasonText(result.reason)).font(.callout)
                } else { Text(tr("模擬設定無效，無法預覽")) }
                Text(tr("啟用策略熱保護時，本版一律保留系統燈號，無法以單次模擬證明已解除熱限制。"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }
        .alert(tr("還原 LED 模擬偏好？"), isPresented: $confirmReset) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("還原"), role: .destructive) { model.reset() }
        } message: { Text(tr("只修改 LED 模擬偏好，不寫入 MagSafe 或其他設定。")) }
    }
}
#endif
