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
        } catch { self.error = "無法保存模擬偏好，請確認範圍與設定版本。" }
    }
    func reset() {
        do {
            let value = try store.reset()
            saved = value
            draft = value
            state = .loaded
            error = nil
        } catch { self.error = "無法還原模擬偏好。" }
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
        case .none: return "無新操作意圖"
        case .allowCharging: return "允許充電"
        case .inhibitCharging: return "禁止充電"
        case .forceDischarge: return "主動放電"
        case .restoreAdapter: return "恢復外部供電"
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("充放電策略 · 僅模擬").font(.title2.weight(.semibold))
                Text("所有設定與預覽僅供模擬；實體充放電控制尚未開放。保存不會執行任何操作。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("啟用策略模擬", isOn: $model.draft.previewEnabled)
                Stepper("充電下限：\(model.draft.lower)%", value: $model.draft.lower, in: 10...90)
                Slider(value: Binding(get: { Double(model.draft.lower) },
                    set: { model.draft.lower = Int($0) }), in: 10...90, step: 1)
                    .accessibilityLabel("充電下限")
                Stepper("充電上限：\(model.draft.upper)%", value: $model.draft.upper, in: 15...100)
                Slider(value: Binding(get: { Double(model.draft.upper) },
                    set: { model.draft.upper = Int($0) }), in: 15...100, step: 1)
                    .accessibilityLabel("充電上限")
                if model.draft.lower < model.draft.upper {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.2))
                            Capsule().fill(Color.accentColor.opacity(0.65))
                                .frame(width: geo.size.width * CGFloat(model.draft.upper - model.draft.lower) / 100)
                                .offset(x: geo.size.width * CGFloat(model.draft.lower) / 100)
                        }
                    }.frame(height: 9).accessibilityHidden(true)
                    Text("充電區間：\(model.draft.lower)%–\(model.draft.upper)%").font(.caption)
                } else {
                    Text("下限必須小於上限").foregroundStyle(.red)
                }
                Toggle("高於上限時模擬主動放電", isOn: $model.draft.dischargeAboveLimit)
                Toggle("休眠前模擬停止充電", isOn: $model.draft.inhibitBeforeSleep)
                Divider()
                Toggle("模擬熱保護", isOn: $model.draft.thermalEnabled)
                Stepper("最高溫度：\(model.draft.maximumCelsius)°C", value: $model.draft.maximumCelsius, in: 30...50)
                Stepper("降溫差值：\(model.draft.hysteresisCelsius)°C", value: $model.draft.hysteresisCelsius, in: 2...10)
                Stepper("恢復等待：\(model.draft.cooldownSeconds) 秒", value: $model.draft.cooldownSeconds, in: 30...600, step: 10)
                Text("恢復門檻：\(model.draft.maximumCelsius - model.draft.hysteresisCelsius)°C；需持續符合降溫條件，非單次測量。")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text("測試情境（非目前電池資料）").font(.headline)
                Stepper("模擬電量：\(fixture.percent)%", value: $fixture.percent, in: 0...100)
                Picker("模擬供電", selection: $fixture.power) {
                    Text("正在充電").tag(PolicyPreviewPower.charging)
                    Text("外部供電、未充電").tag(PolicyPreviewPower.adapterHolding)
                    Text("未接電源").tag(PolicyPreviewPower.disconnected)
                }
                Picker("模擬階段", selection: $fixture.moment) {
                    Text("正常使用").tag(PolicyPreviewMoment.awake)
                    Text("準備休眠").tag(PolicyPreviewMoment.preparingSleep)
                }
                Toggle("提供模擬溫度", isOn: $temperatureKnown)
                Stepper("模擬溫度：\(temperature)°C", value: $temperature, in: 0...90)
                    .disabled(!temperatureKnown)
                if let result {
                    Text("預期意圖：\(intentText(result.intent))").font(.headline)
                    Text("原因：\(result.reason)").font(.caption).textSelection(.enabled)
                    Text(result.thermalInhibitRequired ? "模擬熱限制：禁止充電" : "無本次熱限制")
                        .font(.callout)
                } else {
                    Text("設定無效，無法預覽").foregroundStyle(.secondary)
                }
                Text("單次無歷史模擬，不代表已完成降溫、恢復供電或硬體操作。每次評估不保留控制權。")
                    .font(.caption).foregroundStyle(.secondary)
                if model.state == .needsReset {
                    Text("設定格式不相容，原資料保留，請確認還原後再保存。").font(.callout)
                }
                if let error = model.error { Text(error).font(.callout) }
                Divider()
                HStack {
                    Button("還原預設值…") { confirmReset = true }
                    Spacer()
                    Button("取消修改") { model.discard() }
                    Button("保存模擬設定") { model.apply() }
                        .disabled(!valid || model.state == .needsReset || model.draft == model.saved)
                }
            }.padding(20)
        }
        .alert("還原模擬設定？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("還原", role: .destructive) { model.reset() }
        } message: { Text("只重設模擬策略偏好，不改變真實充電或外觀。") }
    }
}
#endif
