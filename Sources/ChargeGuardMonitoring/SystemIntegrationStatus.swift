#if os(macOS)
import Foundation
import ServiceManagement

// Metadata gate, not a code-signature or installed identity attestation.
// Both system permission readers require an explicit GUI action.
public struct DevelopmentIntegrationContext: Equatable, Sendable {
    public let bundleExtension: String
    public let bundleIdentifier: String?
    public let packageType: String?
    public init(bundleExtension: String, bundleIdentifier: String?, packageType: String?) {
        self.bundleExtension = bundleExtension
        self.bundleIdentifier = bundleIdentifier
        self.packageType = packageType
    }
    public init(bundle: Bundle) {
        self.init(bundleExtension: bundle.bundleURL.pathExtension,
                  bundleIdentifier: bundle.bundleIdentifier,
                  packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String)
    }
    public func permitsStatusQuery(explicitUserAction: Bool) -> Bool {
        explicitUserAction && bundleExtension == "app"
            && bundleIdentifier == "org.chargeguard.development" && packageType == "APPL"
    }
}

public enum LoginItemObservation: String, Encodable, Sendable {
    case notQueried, unsupportedContext, notRegistered, requiresApproval, enabled, notFound, unknown
}
public struct LoginItemStatusReport: Encodable, Equatable, Sendable {
    public let observation: LoginItemObservation
    public let systemStatusQueried: Bool
    public let registrationAvailable = false
    public let removalAvailable = false
    public let launchVerified = false
    public let executionAuthorized = false
}

// Main application only; never the privileged helper. No register,
// unregister, login settings modification, installation or launch.
public enum LoginItemStatusReader {
    public static func inspect(context: DevelopmentIntegrationContext,
                               explicitUserAction: Bool = false) -> LoginItemStatusReport {
        inspect(context: context, explicitUserAction: explicitUserAction,
                read: { SMAppService.mainApp.status })
    }
    internal static func inspect(context: DevelopmentIntegrationContext,
                                 explicitUserAction: Bool,
                                 read: () -> SMAppService.Status) -> LoginItemStatusReport {
        guard explicitUserAction else {
            return .init(observation: .notQueried, systemStatusQueried: false)
        }
        guard context.permitsStatusQuery(explicitUserAction: explicitUserAction) else {
            return .init(observation: .unsupportedContext, systemStatusQueried: false)
        }
        return .init(observation: map(read()), systemStatusQueried: true)
    }
    internal static func map(_ status: SMAppService.Status) -> LoginItemObservation {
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
