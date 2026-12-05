import Foundation

// UI-only preferences: no PolicySettings, helper identity or authorization.
public struct AppearancePreferences: Equatable, Codable, Sendable {
    public var menuBar: MenuBarPreferences
    public var hideMenuBar: Bool
    public init(menuBar: MenuBarPreferences = .init(), hideMenuBar: Bool = false) {
        self.menuBar = menuBar
        self.hideMenuBar = hideMenuBar
    }
}

public enum AppearanceLoadState: Equatable, Sendable {
    case defaults, loaded, needsReset
}
public struct AppearanceLoadResult: Equatable, Sendable {
    public let preferences: AppearancePreferences
    public let state: AppearanceLoadState
}
public enum AppearanceStoreError: Error, Equatable, Sendable {
    case needsReset, invalidEncoding
}

// Serialized caller, one bounded UserDefaults value. Unknown versions or
// malformed records are preserved until the user explicitly resets them.
// Preferences are not a security boundary or a durable operation journal.
public final class AppearancePreferencesStore {
    public static let key = "ChargeGuard.appearance.v1"
    public static let maximumBytes = 4096
    private struct Record: Codable {
        let schemaVersion: Int
        let preferences: AppearancePreferences
    }
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> AppearanceLoadResult {
        guard let raw = defaults.object(forKey: Self.key) else {
            return .init(preferences: .init(), state: .defaults)
        }
        guard let data = raw as? Data, data.count <= Self.maximumBytes,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.schemaVersion == 1 else {
            return .init(preferences: .init(), state: .needsReset)
        }
        // Reject unknown fields, alternate representations and duplicate
        // fields by accepting only the canonical format written here.
        guard let canonical = try? encode(record.preferences), canonical == data else {
            return .init(preferences: .init(), state: .needsReset)
        }
        return .init(preferences: record.preferences, state: .loaded)
    }
    private func encode(_ value: AppearancePreferences) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(schemaVersion: 1, preferences: value))
        guard data.count <= Self.maximumBytes else { throw AppearanceStoreError.invalidEncoding }
        return data
    }
    public func save(_ value: AppearancePreferences) throws {
        guard load().state != .needsReset else { throw AppearanceStoreError.needsReset }
        defaults.set(try encode(value), forKey: Self.key)
    }
    @discardableResult
    public func reset() throws -> AppearancePreferences {
        let value = AppearancePreferences()
        // Explicit reset only, touches this single UI preference key.
        defaults.set(try encode(value), forKey: Self.key)
        return value
    }
}

// Hiding requires an independently reachable preferences window, a regular
// app activation policy and a main menu. Requested state is not actual state.
public enum AppearanceVisibility {
    public static func shouldHide(requested: Bool, windowReady: Bool,
                                  regularActivation: Bool, menuReady: Bool) -> Bool {
        requested && windowReady && regularActivation && menuReady
    }
}
