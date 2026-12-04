import Foundation

// Structural preflight, not a replacement for Foundation's JSON grammar.
// Bound depth before parsing, reject duplicate decoded keys (including escapes).
// Caller bounds bytes. Only UTF-8, no BOM or trailing non-whitespace.
enum StrictJSON {
    static func validate(_ data: Data, maximumDepth: Int) -> Bool {
        guard String(data: data, encoding: .utf8) != nil else { return false }
        var scanner = Scanner(bytes: Array(data), maximumDepth: maximumDepth)
        guard scanner.value(depth: 0) else { return false }
        scanner.space()
        return scanner.index == scanner.bytes.count
    }

    private struct Scanner {
        let bytes: [UInt8]
        let maximumDepth: Int
        var index = 0
        var current: UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func space() {
            while let c = current, [9, 10, 13, 32].contains(c) { index += 1 }
        }
        mutating func take(_ byte: UInt8) -> Bool {
            space()
            guard current == byte else { return false }
            index += 1
            return true
        }
        mutating func string() -> Range<Int>? {
            space()
            let start = index
            guard current == 34 else { return nil }
            index += 1
            while let c = current {
                index += 1
                if c == 34 { return start..<index }
                if c < 32 { return nil }
                if c == 92 {
                    guard current != nil else { return nil }
                    index += 1
                }
            }
            return nil
        }
        mutating func value(depth: Int) -> Bool {
            space()
            switch current {
            case 123:
                guard depth < maximumDepth, take(123) else { return false }
                if take(125) { return true }
                var keys = Set<String>()
                repeat {
                    guard let span = string(),
                          let key = try? JSONDecoder().decode(String.self, from: Data(bytes[span])),
                          keys.insert(key).inserted, take(58), value(depth: depth + 1) else { return false }
                    if take(125) { return true }
                } while take(44)
                return false
            case 91:
                guard depth < maximumDepth, take(91) else { return false }
                if take(93) { return true }
                repeat {
                    guard value(depth: depth + 1) else { return false }
                    if take(93) { return true }
                } while take(44)
                return false
            case 34:
                return string() != nil
            default:
                let start = index
                while let c = current, ![9,10,13,32,44,93,125].contains(c) { index += 1 }
                return index > start
            }
        }
    }
}
