#if os(macOS)
import Foundation
import SwiftUI
import UserNotifications
import ChargeGuardCore
import ChargeGuardMonitoring

final class NotificationPreviewModel: ObservableObject {
    @Published private(set) var saved: NotificationPreviewPreferences
    @Published var draft: NotificationPreviewPreferences
    @Published private(set) var state: NotificationPreviewLoadState
    @Published private(set) var error: String?
    @Published private(set) var report: NotificationReport?
    @Published private(set) var elapsed = 0
    @Published private(set) var wall = NotificationPreviewSession.initialWall
    private var session: NotificationPreviewSession?
    private let store: NotificationPreviewStore

    @Published private(set) var authorization: NotificationAuthorizationReport?
    @Published private(set) var checkingAuthorization = false
    @Published private(set) var authorizationError: String?
    private var queryToken: UUID?

    init(store: NotificationPreviewStore = .init()) {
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
        } catch { self.error = tr("無法保存通知模擬偏好。") }
    }
    func reset() {
        do {
            let p = try store.reset()
            saved = p
            draft = p
            state = .loaded
            error = nil
            resetTimeline()
        } catch { self.error = tr("無法還原通知模擬偏好。") }
    }
    func resetTimeline() {
        session = nil
        report = nil
        elapsed = 0
        wall = NotificationPreviewSession.initialWall
        error = nil
    }
    private func run(_ action: (NotificationPreviewSession) throws -> NotificationReport) {
        do {
            let active: NotificationPreviewSession
            if let session { active = session }
            else {
                active = try NotificationPreviewSession(simulationAllowed: true)
                session = active
            }
            report = try action(active)
            elapsed = active.elapsed
            wall = active.wall
            error = nil
        } catch { self.error = tr("模擬時間超出範圍或無法評估，請重設測試時間軸。") }
    }
    func preview(_ events: Set<NotificationEvent>) {
        run { $0.evaluate(events, preferences: draft) }
    }
    func mute() { run { try $0.muteThermalToday(preferences: draft) } }
    func advance(_ seconds: Int) { run { try $0.advance(seconds: seconds, preferences: draft) } }
    func nextDay() { run { try $0.nextDay(preferences: draft) } }

    // Only explicit GUI action, not startup, self-check, test, or CLI.
    // Querying status is not requesting permission or sending a notification.
    func inspectAuthorization() {
        precondition(Thread.isMainThread)
        guard !checkingAuthorization else { return }
        authorization = nil
        authorizationError = nil
        guard DevelopmentIntegrationContext(bundle: .main).permitsStatusQuery(explicitUserAction: true) else {
            authorizationError = tr("請使用開發用 ChargeGuard.app 查詢，裸執行檔不支援。")
            return
        }
        let token = UUID()
        queryToken = token
        checkingAuthorization = true
        NotificationAuthorizationReader.inspect(center: UNUserNotificationCenter.current()) { [weak self] value in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queryToken == token else { return }
                self.queryToken = nil
                self.checkingAuthorization = false
                self.authorization = value
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.queryToken == token else { return }
            self.queryToken = nil
            self.checkingAuthorization = false
            self.authorizationError = tr("權限查詢未及時回應，請重新查詢。")
        }
    }
}

struct NotificationPreviewPanel: View {
    @ObservedObject var model: NotificationPreviewModel
    @State private var event: NotificationEvent = .chargingOverheat
    @State private var includeCritical = false
    @State private var confirmReset = false

    private func eventName(_ event: NotificationEvent) -> String {
        switch event {
        case .controlReviewRequired: return tr("控制需要人工檢查")
        case .criticalBattery: return tr("嚴重低電量")
        case .helperUnavailable: return tr("Helper 無法使用")
        case .chargingOverheat: return tr("充電過熱")
        case .dischargingOverheat: return tr("放電過熱")
        case .overheat: return tr("電池過熱")
        case .temperatureUnavailable: return tr("溫度資料無法取得")
        case .lowBattery: return tr("低電量")
        case .cooldownVerified: return tr("已驗證降溫恢復（模擬事件）")
        }
    }
    private func dispositionName(_ disposition: NotificationDisposition) -> String {
        switch disposition {
        case .preview: return tr("可預覽")
        case .disabled: return tr("通知模擬關閉")
        case .categoryDisabled: return tr("分類關閉")
        case .mutedToday: return tr("今日靜音")
        case .duplicate: return tr("重複事件抑制")
        case .rateLimited: return tr("通知間隔限制")
        case .invalidClock: return tr("時間異常")
        }
    }
    private func authorizationName(_ state: NotificationAuthorizationState) -> String {
        switch state {
        case .notDetermined: return tr("尚未決定")
        case .denied: return tr("未允許")
        case .authorized: return tr("已授權")
        case .provisional: return tr("暫時授權")
        case .unknown: return tr("未知")
        }
    }
    private func utc(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("通知設定 · 僅模擬")).font(.title2.weight(.semibold))
                Text(tr("通知偏好不會解除熱保護、改變電池控制，也不會發送 macOS 通知。"))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(tr("啟用通知模擬"), isOn: $model.draft.enabled)
                Toggle(tr("過熱及降溫提醒"), isOn: $model.draft.thermalReminders)
                Toggle(tr("一般低電量提醒"), isOn: $model.draft.batteryReminders)
                Text(tr("嚴重低電量及控制異常不受分類開關或過熱靜音影響；總開關仍會停止所有通知預覽。"))
                    .font(.caption).foregroundStyle(.secondary)
                if model.state == .needsReset {
                    Text(tr("設定格式不相容，原資料保留；須確認還原後才能保存。")).font(.callout)
                }
                HStack {
                    Button(tr("還原預設值…")) { confirmReset = true }
                    Spacer()
                    Button(tr("取消修改")) { model.discard() }
                    Button(tr("保存模擬設定")) { model.apply() }
                        .disabled(model.state == .needsReset || model.draft == model.saved)
                }
                Divider()
                Text(tr("macOS 通知授權（唯讀）")).font(.headline)
                Button(model.checkingAuthorization ? tr("查詢中…") : tr("查詢目前權限")) { model.inspectAuthorization() }
                    .disabled(model.checkingAuthorization)
                if let value = model.authorization {
                    Text(tr("上次查詢：{0}", authorizationName(value.state)))
                    Text(tr("提示：{0}；音效：{1}", value.alertsEnabled ? tr("開啟") : tr("關閉"), value.soundsEnabled ? tr("開啟") : tr("關閉")))
                        .font(.caption)
                } else if let error = model.authorizationError {
                    Text(error).font(.caption)
                } else { Text(tr("尚未取得權限狀態")).font(.caption) }
                if let value = model.authorization, value.state == .denied {
                    Text(tr("若需變更通知權限，請由使用者在 macOS 系統設定的通知頁面操作。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(tr("本版本只查詢通知授權，不會請求權限。正式授權請求需確認發行身分及使用者同意。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(tr("即使系統已授權，本版本仍不具備通知發送功能。"))
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text(tr("通知測試時間軸（固定 UTC，非今天實際日期）")).font(.headline)
                Text(utc(model.wall)).font(.caption.monospacedDigit())
                Picker(tr("模擬事件"), selection: $event) {
                    ForEach(NotificationEvent.allCases, id: \.self) { item in
                        Text(eventName(item)).tag(item)
                    }
                }
                Toggle(tr("同時加入嚴重低電量"), isOn: $includeCritical)
                HStack {
                    Button(tr("測試通知")) { model.preview(includeCritical ? [event, .criticalBattery] : [event]) }
                    Button(tr("模擬今日靜音")) { model.mute() }
                    Button(tr("下一日")) { model.nextDay() }
                }
                HStack {
                    Button(tr("+30 秒")) { model.advance(30) }
                    Button(tr("+300 秒")) { model.advance(300) }
                    Spacer()
                    Button(tr("重設時間軸")) { model.resetTimeline() }
                }
                if let report = model.report {
                    if let until = report.thermalMuteUntil {
                        Text(tr("模擬靜音至：{0}", utc(until))).font(.caption)
                    } else { Text(tr("未靜音")).font(.caption) }
                    Text(tr("上次測試結果（使用當時的草稿）")).font(.caption)
                    ForEach(report.decisions, id: \.event) { decision in
                        HStack {
                            Text(eventName(decision.event))
                            Spacer()
                            Text(dispositionName(decision.disposition))
                        }.font(.callout)
                    }
                }
                if let error = model.error { Text(error).font(.callout) }
                Text(tr("時間軸、靜音與測試歷史僅在本次 App 工作階段有效，不是實際系統通知。"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }
        .alert(tr("還原通知模擬設定？"), isPresented: $confirmReset) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("還原"), role: .destructive) { model.reset() }
        } message: { Text(tr("只重設通知模擬偏好及測試時間軸，不修改 macOS 權限或其他設定。")) }
    }
}
#endif
