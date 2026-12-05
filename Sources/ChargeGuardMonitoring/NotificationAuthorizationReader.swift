#if os(macOS)
import Foundation
import UserNotifications

public enum NotificationAuthorizationState: String, Encodable, Sendable {
    case notDetermined, denied, authorized, provisional, unknown
}
public struct NotificationAuthorizationReport: Encodable, Sendable {
    public let state: NotificationAuthorizationState
    public let alertsEnabled: Bool
    public let soundsEnabled: Bool
    public let deliveryAuthorized = false
}
public enum NotificationAuthorizationReader {
    internal static func map(_ status: UNAuthorizationStatus) -> NotificationAuthorizationState {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        default: return .unknown
        }
    }
    // Only a future bundled GUI caller supplies its own center. No use of
    // current() in CLI/tests, no authorization prompt and no scheduling.
    public static func inspect(center: UNUserNotificationCenter,
                               completion: @escaping @Sendable (NotificationAuthorizationReport) -> Void) {
        center.getNotificationSettings { settings in
            completion(.init(state: map(settings.authorizationStatus),
                             alertsEnabled: settings.alertSetting == .enabled,
                             soundsEnabled: settings.soundSetting == .enabled))
        }
    }
}
#endif
