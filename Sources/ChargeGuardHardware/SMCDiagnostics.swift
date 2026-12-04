import Foundation

// Fixed research catalog. No arbitrary key enumeration, raw key string input,
// driver selector, user-client connection, or control operation.
public enum SMCKeyDescriptor: String, CaseIterable, Encodable, Sendable {
    case batteryTemperature0 = "TB0T"
    case batteryTemperature1 = "TB1T"
    case batteryTemperature2 = "TB2T"
}
public enum SMCServiceStatus: String, Encodable, Sendable {
    case present, absent, ambiguous, unavailable, unsupported, simulated
}
public enum SMCDiagnosticSource: String, Encodable, Sendable {
    case registryDiscovery, mock
}
public enum SMCReadingStatus: String, Encodable, Sendable {
    case decodedFixture, missing, permissionDenied, transportFailure
    case unsupportedFormat, invalidLength, outsideDiagnosticRange, nativeReadNotImplemented
}

// Untrusted fixture response. The fixed catalog is the only request surface.
// A future native transport needs its own ABI and privilege review.
public struct SMCEncodedValue: Sendable {
    public let type: String
    public let bytes: [UInt8]
    public init(type: String, bytes: [UInt8]) {
        self.type = type
        self.bytes = bytes
    }
}
public enum SMCFixtureResponse: Sendable {
    case value(SMCEncodedValue), missing, permissionDenied, transportFailure
}

public struct SMCReading: Encodable, Sendable {
    public let key: SMCKeyDescriptor
    public let status: SMCReadingStatus
    public let candidateCelsius: Double?
    public let physicallyVerified = false
    public let usableForPolicy = false
}
public enum SMCValueDecoder {
    // Only the historical signed big-endian 7.8 encoding is modeled.
    // No guessing byte order, float variants, units or key semantics.
    public static func decodeFixture(_ response: SMCFixtureResponse, key: SMCKeyDescriptor) -> SMCReading {
        func result(_ status: SMCReadingStatus, _ value: Double? = nil) -> SMCReading {
            .init(key: key, status: status, candidateCelsius: value)
        }
        switch response {
        case .missing: return result(.missing)
        case .permissionDenied: return result(.permissionDenied)
        case .transportFailure: return result(.transportFailure)
        case .value(let raw):
            guard raw.type == "sp78" else { return result(.unsupportedFormat) }
            guard raw.bytes.count == 2 else { return result(.invalidLength) }
            let bits = UInt16(raw.bytes[0]) << 8 | UInt16(raw.bytes[1])
            let value = Double(Int16(bitPattern: bits)) / 256
            // Broad diagnostic plausibility filter, not a thermal threshold.
            guard (-20...100).contains(value) else { return result(.outsideDiagnosticRange) }
            return result(.decodedFixture, value)
        }
    }
}

public struct MockSMCTransport: Sendable {
    private let responses: [SMCKeyDescriptor: SMCFixtureResponse]
    public init(responses: [SMCKeyDescriptor: SMCFixtureResponse]) {
        self.responses = responses
    }
    public func read(_ key: SMCKeyDescriptor) -> SMCFixtureResponse {
        responses[key] ?? .missing
    }
    public static var example: Self {
        .init(responses: [
            .batteryTemperature0: .value(.init(type: "sp78", bytes: [32, 128])),
            .batteryTemperature1: .value(.init(type: "sp78", bytes: [33, 64])),
            .batteryTemperature2: .missing
        ])
    }
}
public struct SMCDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let source: SMCDiagnosticSource
    public let service: SMCServiceStatus
    public let readings: [SMCReading]
    public let nativeKeyReadAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}
public enum SMCReadOnlyClient {
    public static func fixture(_ transport: MockSMCTransport = .example) -> SMCDiagnosticReport {
        .init(source: .mock, service: .simulated,
              readings: SMCKeyDescriptor.allCases.map { SMCValueDecoder.decodeFixture(transport.read($0), key: $0) })
    }
    public static func system() -> SMCDiagnosticReport {
        .init(source: .registryDiscovery, service: SMCServiceDiscovery.status(),
              readings: SMCKeyDescriptor.allCases.map {
                  .init(key: $0, status: .nativeReadNotImplemented, candidateCelsius: nil)
              })
    }
}
