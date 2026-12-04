import Foundation

public struct MonitoringConfiguration {
    public let interval: TimeInterval
    public let debounce: TimeInterval
    public var maxAge: TimeInterval { interval * 2 + debounce }

    public init?(interval: TimeInterval = 30, debounce: TimeInterval = 0.25) {
        guard interval.isFinite, (1...300).contains(interval),
              debounce.isFinite, (0...1).contains(debounce) else { return nil }
        self.interval = interval
        self.debounce = debounce
    }
}
