import Foundation

public enum MenuBarMode: String, CaseIterable, Hashable, Codable, Sendable {
    case fixed, dynamic, percentage, remainingTime
}
public struct MenuBarPreferences: Equatable, Codable, Sendable {
    public var mode: MenuBarMode
    public var colored: Bool
    public var powerIndicator: Bool
    public init(mode: MenuBarMode = .fixed, colored: Bool = false, powerIndicator: Bool = true) {
        self.mode = mode
        self.colored = colored
        self.powerIndicator = powerIndicator
    }
}
public enum MenuBarGlyph: String, Sendable {
    case fixed, unknown, empty, quarter, half, threeQuarters, full
}
public enum MenuBarPowerIndicator: String, Sendable { case none, charging, externalPower }
public enum MenuBarTone: String, Sendable { case system, warning, charging }
public struct MenuBarDescriptor: Equatable, Sendable {
    public let glyph: MenuBarGlyph
    public let text: String?
    public let indicator: MenuBarPowerIndicator
    public let tone: MenuBarTone
    public let phase: PresentationPhase
}

// Pure UI mapping. Consumes the read-only presentation only, never settings
// that control charging, raw sensor snapshots, or mock hardware decisions.
public enum MenuBarPresentation {
    public static func describe(_ value: ReadOnlyPresentation?,
                                preferences: MenuBarPreferences = .init()) -> MenuBarDescriptor {
        let phase = value?.phase ?? .waiting
        let observed = phase == .observed && value?.source == .ioPowerSources && value?.presence == .present
        let soc = observed ? value?.chargePercent.flatMap { percent -> Double? in
            percent.isFinite && (0...100).contains(percent) ? percent : nil
        } : nil
        let glyph: MenuBarGlyph
        if preferences.mode == .fixed { glyph = .fixed }
        else if let soc {
            switch soc {
            case 0..<13: glyph = .empty
            case 13..<38: glyph = .quarter
            case 38..<63: glyph = .half
            case 63..<88: glyph = .threeQuarters
            default: glyph = .full
            }
        } else { glyph = .unknown }

        let charging = observed && value?.powerSource == .adapter && value?.isCharging == true
        let external = observed && value?.powerSource == .adapter && value?.isCharging == false
        let indicator: MenuBarPowerIndicator = preferences.powerIndicator && preferences.mode != .fixed
            ? (charging ? .charging : external ? .externalPower : .none) : .none
        let text: String?
        switch preferences.mode {
        case .fixed, .dynamic: text = nil
        case .percentage: text = soc.map { "\(Int($0.rounded(.down)))%" } ?? "—"
        case .remainingTime:
            var minutes: Int?
            if charging { minutes = value?.minutesToFull }
            else if observed, value?.powerSource == .battery, value?.isCharging == false { minutes = value?.minutesToEmpty }
            // A bounded observed estimate, not a countdown or prediction.
            if let minutes, (0...10080).contains(minutes) {
                text = String(format: "%d:%02d", minutes / 60, minutes % 60)
            } else { text = "—" }
        }
        let tone: MenuBarTone
        if !preferences.colored || preferences.mode == .fixed || !observed { tone = .system }
        else if let soc, soc <= 20 { tone = .warning }
        else if charging { tone = .charging }
        else { tone = .system }
        return .init(glyph: glyph, text: text, indicator: indicator, tone: tone, phase: phase)
    }
}
