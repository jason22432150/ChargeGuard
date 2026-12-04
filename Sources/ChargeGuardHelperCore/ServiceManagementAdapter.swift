#if os(macOS)
import ServiceManagement

// Read-only bridge. No service name, bundle ID or plist is invented here.
// Host may pass its own configured SMAppService after packaging is defined.
// This file deliberately never invokes register(), unregister(), or settings UI.
public enum ServiceManagementAdapter {
    public static func status(of service: SMAppService) -> RegistrationStatus {
        map(service.status)
    }

    public static func map(_ status: SMAppService.Status) -> RegistrationStatus {
        switch status {
        case .notRegistered: return .notRegistered
        case .requiresApproval: return .requiresApproval
        case .enabled: return .enabled
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }
}
#endif
