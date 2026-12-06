import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum FirmwareEvidenceStatus: String, Encodable, Sendable {
    case available, partial, identityMismatch, identityIncomplete, identityChanged
    case commandFailed, invalidOutput, conflictingFirmwareFields, unsupportedPlatform
}

public enum FirmwareEvidenceSource: String, Encodable, Sendable {
    case systemProfiler, none
}

public enum FirmwareVersionField: String, Encodable, Sendable {
    case bootROMVersion = "boot_rom_version"
    case systemFirmwareVersion = "system_firmware_version"
}

public enum IBridgeEvidenceStatus: String, Encodable, Sendable {
    case notInspected, notReported, observed, ambiguous
}

public struct IBridgeFirmwareEvidence: Encodable, Equatable, Sendable {
    public let status: IBridgeEvidenceStatus
    public let modelName: String?
    public let build: String?

    fileprivate init(status: IBridgeEvidenceStatus, modelName: String? = nil, build: String? = nil) {
        self.status = status
        self.modelName = modelName
        self.build = build
    }

    fileprivate static let notInspected = IBridgeFirmwareEvidence(status: .notInspected)
}

public struct FirmwareEvidence: Encodable, Equatable, Sendable {
    public let schemaVersion = 1
    public let revision = "CG-P08-002-v1"
    public let status: FirmwareEvidenceStatus
    public let source: FirmwareEvidenceSource
    // The profiler's model identifier is returned only as an allowlisted field.
    // Firmware is bound to HostIdentity only when the identifiers match exactly.
    public let reportedModel: String?
    public let modelMatchesHost: Bool?
    public let firmwareVersion: String?
    public let firmwareField: FirmwareVersionField?
    public let osLoaderVersion: String?
    public let chipType: String?
    public let iBridge: IBridgeFirmwareEvidence
    public let physicalMachineVerified = false
    public let executionAuthorized = false

    fileprivate init(status: FirmwareEvidenceStatus, source: FirmwareEvidenceSource,
                     reportedModel: String? = nil, modelMatchesHost: Bool? = nil,
                     firmwareVersion: String? = nil, firmwareField: FirmwareVersionField? = nil,
                     osLoaderVersion: String? = nil, chipType: String? = nil,
                     iBridge: IBridgeFirmwareEvidence = .notInspected) {
        self.status = status
        self.source = source
        self.reportedModel = reportedModel
        self.modelMatchesHost = modelMatchesHost
        self.firmwareVersion = firmwareVersion
        self.firmwareField = firmwareField
        self.osLoaderVersion = osLoaderVersion
        self.chipType = chipType
        self.iBridge = iBridge
    }

    fileprivate func invalidatedForIdentityChange() -> FirmwareEvidence {
        .init(status: .identityChanged, source: source)
    }
}

public enum NativeChargeLimitInspection: String, Encodable, Sendable {
    case notInspected
}

public struct FirmwareDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let revision = "CG-P08-002-v1"
    public let host: HostIdentity
    public let identityConsistent: Bool
    public let firmware: FirmwareEvidence
    // This is only a model-catalog expectation, never a physical T2 attestation.
    public let intelModelEvidence: IntelChipModelEvidence
    public let actualT2Present: Bool? = nil
    public let nativeChargeLimitInspection = NativeChargeLimitInspection.notInspected
    public let physicalMachineVerified = false
    public let executionAuthorized = false

    public static func collect() -> FirmwareDiagnosticReport {
        collect(hostReader: HostIdentityReader.read, firmwareReader: FirmwareEvidenceReader())
    }

    // Internal injection keeps CI deterministic and prevents tests from probing
    // the host's real System Profiler inventory.
    static func collect(hostReader: () -> HostIdentity,
                        firmwareReader: FirmwareEvidenceReader) -> FirmwareDiagnosticReport {
        let before = hostReader()
        let observed = firmwareReader.read(expectedModel: before.model)
        let after = hostReader()
        let consistent = before == after
        let evidence = consistent ? observed : observed.invalidatedForIdentityChange()
        let modelEvidence: IntelChipModelEvidence
        if consistent, let identity = HardwareIdentity(host: before) {
            modelEvidence = IntelModelCatalog.classify(identity)
        } else {
            modelEvidence = .unknown
        }
        return .init(host: before, identityConsistent: consistent,
                     firmware: evidence, intelModelEvidence: modelEvidence)
    }
}

private enum FirmwareCaptureError: Error {
    case commandFailed
    case oversizedOutput
}

private enum FirmwareParseError: Error {
    case invalidOutput
    case conflictingFirmwareFields
}

private struct SystemProfilerHardwareRecord {
    let model: String
    let firmwareVersion: String?
    let firmwareField: FirmwareVersionField?
    let osLoaderVersion: String?
    let chipType: String?
    let iBridge: IBridgeFirmwareEvidence
}

public struct FirmwareEvidenceReader {
    private static let maximumOutputBytes = 256 * 1024
    private let capture: () throws -> Data

    public init() {
        capture = Self.captureSystemProfiler
    }

    init(capture: @escaping () throws -> Data) {
        self.capture = capture
    }

    public func read(expectedModel: String?) -> FirmwareEvidence {
        #if !os(macOS)
        return .init(status: .unsupportedPlatform, source: .none)
        #else
        let data: Data
        do {
            data = try capture()
        } catch {
            return .init(status: .commandFailed, source: .none)
        }
        guard data.count <= Self.maximumOutputBytes else {
            return .init(status: .invalidOutput, source: .systemProfiler)
        }
        do {
            let record = try Self.parse(data)
            guard let expectedModel, Self.validModel(expectedModel) else {
                return .init(status: .identityIncomplete, source: .systemProfiler,
                             reportedModel: record.model)
            }
            guard expectedModel == record.model else {
                return .init(status: .identityMismatch, source: .systemProfiler,
                             reportedModel: record.model, modelMatchesHost: false)
            }
            let status: FirmwareEvidenceStatus = record.firmwareVersion == nil ? .partial : .available
            return .init(status: status, source: .systemProfiler, reportedModel: record.model,
                         modelMatchesHost: true, firmwareVersion: record.firmwareVersion,
                         firmwareField: record.firmwareField, osLoaderVersion: record.osLoaderVersion,
                         chipType: record.chipType, iBridge: record.iBridge)
        } catch FirmwareParseError.conflictingFirmwareFields {
            return .init(status: .conflictingFirmwareFields, source: .systemProfiler)
        } catch {
            return .init(status: .invalidOutput, source: .systemProfiler)
        }
        #endif
    }

    private static func parse(_ data: Data) throws -> SystemProfilerHardwareRecord {
        guard data.count <= maximumOutputBytes,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hardware = root["SPHardwareDataType"] as? [[String: Any]] else {
            throw FirmwareParseError.invalidOutput
        }
        let overview = hardware.filter { ($0["_name"] as? String) == "hardware_overview" }
        guard overview.count == 1, let item = overview.first,
              let model = try optionalString("machine_model", in: item),
              validModel(model) else {
            throw FirmwareParseError.invalidOutput
        }

        let bootROM = try optionalString("boot_rom_version", in: item)
        let systemFirmware = try optionalString("system_firmware_version", in: item)
        if let bootROM, let systemFirmware, bootROM != systemFirmware {
            throw FirmwareParseError.conflictingFirmwareFields
        }
        let firmware = bootROM ?? systemFirmware
        let firmwareField: FirmwareVersionField? = bootROM != nil ? .bootROMVersion :
            (systemFirmware != nil ? .systemFirmwareVersion : nil)
        let osLoader = try optionalString("os_loader_version", in: item)
        let chipType = try optionalString("chip_type", in: item)

        let bridge: IBridgeFirmwareEvidence
        if let rawBridge = root["SPiBridgeDataType"] {
            guard let items = rawBridge as? [[String: Any]] else {
                throw FirmwareParseError.invalidOutput
            }
            if items.isEmpty {
                bridge = .init(status: .notReported)
            } else if items.count != 1 {
                bridge = .init(status: .ambiguous)
            } else {
                let bridgeModel = try optionalString("ibridge_model_name", in: items[0])
                let bridgeBuild = try optionalString("ibridge_build", in: items[0])
                bridge = bridgeModel == nil && bridgeBuild == nil
                    ? .init(status: .notReported)
                    : .init(status: .observed, modelName: bridgeModel, build: bridgeBuild)
            }
        } else {
            bridge = .init(status: .notReported)
        }

        return .init(model: model, firmwareVersion: firmware, firmwareField: firmwareField,
                     osLoaderVersion: osLoader, chipType: chipType, iBridge: bridge)
    }

    private static func optionalString(_ key: String, in object: [String: Any]) throws -> String? {
        guard let raw = object[key] else { return nil }
        guard let value = raw as? String, let normalized = normalizedText(value) else {
            throw FirmwareParseError.invalidOutput
        }
        return normalized
    }

    private static func normalizedText(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 128,
              trimmed.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return trimmed
    }

    private static func validModel(_ value: String) -> Bool {
        guard (1...64).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [44, 45, 46, 95].contains($0)
        }
    }

    private static func captureSystemProfiler() throws -> Data {
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "15", "SPHardwareDataType", "SPiBridgeDataType"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw FirmwareCaptureError.commandFailed
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard data.count <= maximumOutputBytes else { throw FirmwareCaptureError.oversizedOutput }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw FirmwareCaptureError.commandFailed
        }
        return data
        #else
        throw FirmwareCaptureError.commandFailed
        #endif
    }
}
