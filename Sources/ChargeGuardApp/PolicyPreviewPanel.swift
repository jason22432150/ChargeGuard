#if os(macOS)
import SwiftUI
import ChargeGuardCore

final class PolicyPreviewModel: ObservableObject {
    @Published private(set) var saved: PolicyPreviewPreferences
    @Published var draft: PolicyPreviewPreferences
    @Published private(set) var state: PolicyPreviewLoadState
    @Published private(set) var error: String?
    private let store: PolicyPreviewStore

    init(store: PolicyPreviewStore = .init()) {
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
        } catch { self.error = tr("無法保存模擬偏好，請確認範圍與設定版本。") }
    }
    func reset() {
        do {
            let value = try store.reset()
            saved = value
            draft = value
            state = .loaded
            error = nil
        } catch { self.error = tr("無法還原模擬偏好。") }
    }
}

struct PolicyPreviewPanel: View {
    @ObservedObject var model: PolicyPreviewModel
    @State private var fixture = PolicyPreviewFixture()
    @State private var temperatureKnown = true
    @State private var temperature = 35
    @State private var confirmReset = false

    private var valid: Bool { (try? model.draft.validatedSettings()) != nil }
    private var result: PolicyPreviewResult? {
        var example = fixture
        example.temperatureCelsius = temperatureKnown ? temperature : nil
        return try? PolicyPreviewEvaluator.evaluate(model.draft, fixture: example, simulationAllowed: true)
    }
    private func intentText(_ intent: PolicyIntent) -> String {
        switch intent {
        case .none: return tr("無新操作意圖")
        case .allowCharging: return tr("允許充電")
        case .inhibitCharging: return tr("禁止充電")
        case .forceDischarge: return tr("主動放電")
        case .restoreAdapter: return tr("恢復外部供電")
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("充放電策略 · 僅模擬")).font(.title2.weight(.semibold))
                Text(tr("所有設定與預覽僅供模擬；實體充放電控制尚未開放。保存不會執行任何操作。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(tr("啟用策略模擬"), isOn: $model.draft.previewEnabled)
                Stepper(tr("充電下限：{0}%", String(model.draft.lower)), value: $model.draft.lower, in: 10...90)
                Slider(value: Binding(get: { Double(model.draft.lower) },
                    set: { model.draft.lower = Int($0) }), in: 10...90, step: 1)
                    .accessibilityLabel(tr("充電下限"))
                Stepper(tr("充電上限：{0}%", String(model.draft.upper)), value: $model.draft.upper, in: 15...100)
                Slider(value: Binding(get: { Double(model.draft.upper) },
                    set: { model.draft.upper = Int($0) }), in: 15...100, step: 1)
                    .accessibilityLabel(tr("充電上限"))
                if model.draft.lower < model.draft.upper {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.2))
                            Capsule().fill(Color.accentColor.opacity(0.65))
                                .frame(width: geo.size.width * CGFloat(model.draft.upper - model.draft.lower) / 100)
                                .offset(x: geo.size.width * CGFloat(model.draft.lower) / 100)
                        }
                    }.frame(height: 9).accessibilityHidden(true)
                    Text(tr("充電區間：{0}%–{1}%", String(model.draft.lower), String(model.draft.upper))).font(.caption)
                } else {
                    Text(tr("下限必須小於上限")).foregroundStyle(.red)
                }
                Toggle(tr("高於上限時模擬主動放電"), isOn: $model.draft.dischargeAboveLimit)
                Toggle(tr("休眠前模擬停止充電"), isOn: $model.draft.inhibitBeforeSleep)
                Divider()
                Toggle(tr("模擬熱保護"), isOn: $model.draft.thermalEnabled)
                Stepper(tr("最高溫度：{0}°C", String(model.draft.maximumCelsius)), value: $model.draft.maximumCelsius, in: 30...50)
                Stepper(tr("降溫差值：{0}°C", String(model.draft.hysteresisCelsius)), value: $model.draft.hysteresisCelsius, in: 2...10)
                Stepper(tr("恢復等待：{0} 秒", String(model.draft.cooldownSeconds)), value: $model.draft.cooldownSeconds, in: 30...600, step: 10)
                Text(tr("恢復門檻：{0}°C；需持續符合降溫條件，非單次測量。", String(model.draft.maximumCelsius - model.draft.hysteresisCelsius)))
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text(tr("測試情境（非目前電池資料）")).font(.headline)
                Stepper(tr("模擬電量：{0}%", String(fixture.percent)), value: $fixture.percent, in: 0...100)
                Picker(tr("模擬供電"), selection: $fixture.power) {
                    Text(tr("正在充電")).tag(PolicyPreviewPower.charging)
                    Text(tr("外部供電、未充電")).tag(PolicyPreviewPower.adapterHolding)
                    Text(tr("未接電源")).tag(PolicyPreviewPower.disconnected)
                }
                Picker(tr("模擬階段"), selection: $fixture.moment) {
                    Text(tr("正常使用")).tag(PolicyPreviewMoment.awake)
                    Text(tr("準備休眠")).tag(PolicyPreviewMoment.preparingSleep)
                }
                Toggle(tr("提供模擬溫度"), isOn: $temperatureKnown)
                Stepper(tr("模擬溫度：{0}°C", String(temperature)), value: $temperature, in: 0...90)
                    .disabled(!temperatureKnown)
                if let result {
                    Text(tr("預期意圖：{0}", intentText(result.intent))).font(.headline)
                    Text(tr("原因：{0}", result.reason)).font(.caption).textSelection(.enabled)
                    Text(result.thermalInhibitRequired ? tr("模擬熱限制：禁止充電") : tr("無本次熱限制"))
                        .font(.callout)
                } else {
                    Text(tr("設定無效，無法預覽")).foregroundStyle(.secondary)
                }
                Text(tr("單次無歷史模擬，不代表已完成降溫、恢復供電或硬體操作。每次評估不保留控制權。"))
                    .font(.caption).foregroundStyle(.secondary)
                if model.state == .needsReset {
                    Text(tr("設定格式不相容，原資料保留，請確認還原後再保存。")).font(.callout)
                }
                if let error = model.error { Text(error).font(.callout) }
                Divider()
                HStack {
                    Button(tr("還原預設值…")) { confirmReset = true }
                    Spacer()
                    Button(tr("取消修改")) { model.discard() }
                    Button(tr("保存模擬設定")) { model.apply() }
                        .disabled(!valid || model.state == .needsReset || model.draft == model.saved)
                }
            }.padding(20)
        }
        .alert(tr("還原模擬設定？"), isPresented: $confirmReset) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("還原"), role: .destructive) { model.reset() }
        } message: { Text(tr("只重設模擬策略偏好，不改變真實充電或外觀。")) }
    }
}
#endif
