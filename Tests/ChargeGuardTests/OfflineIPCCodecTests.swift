import Foundation
import XCTest
import ChargeGuardIPC

final class OfflineIPCCodecTests: XCTestCase {
    private let requestID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let sessionID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let operationID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let nonce = String(repeating: "ab", count: 32)

    private func request(_ command: OfflineIPCCommand = .syntheticStatus,
                         sequence: UInt64 = 1, nonce replacement: String? = nil,
                         requestID replacementID: UUID? = nil,
                         sessionID replacementSession: UUID? = nil) throws -> OfflineIPCRequest {
        try OfflineIPCRequest(requestID: replacementID ?? requestID,
            sessionID: replacementSession ?? sessionID, nonce: replacement ?? nonce,
            sequence: sequence, command: command)
    }

    private func json(_ request: OfflineIPCRequest) throws -> String {
        String(decoding: try OfflineIPCCodec.encodeRequest(request), as: UTF8.self)
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", Int($0)) }.joined()
    }

    func testRoundTripAllClosedCommandsAndSequenceExtremes() throws {
        var commands: [OfflineIPCCommand] = [.syntheticStatus, .recoveryLookup(operationID)]
        commands += IPCScenario.allCases.map { .mockOperation($0) }
        for command in commands {
            for sequence in [UInt64(1), UInt64.max] {
                let original = try request(command, sequence: sequence)
                let decoded = try OfflineIPCCodec.decodeRequest(OfflineIPCCodec.encodeRequest(original))
                XCTAssertEqual(decoded, original)
                XCTAssertFalse(decoded.executionAuthorized)
            }
        }
        XCTAssertFalse(OfflineIPCVersion2.productionAvailable)
        XCTAssertFalse(OfflineIPCVersion2.executionAuthorized)
    }

    func testRejectNonCanonicalSequence() throws {
        let original = try json(request())
        let invalid = ["0", "01", "+1", "-1", "1.0", "1e0", " 1",
                       "18446744073709551616", "", "１"]
        for value in invalid {
            let changed = original.replacingOccurrences(of: #""sequence":"1""#,
                                                        with: "\"sequence\":\"\(value)\"")
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data(changed.utf8)), value)
        }
        for token in ["1", "2", "true", "null", "1.0", "1e0"] {
            let changed = original.replacingOccurrences(of: #""sequence":"1""#,
                                                        with: "\"sequence\":\(token)")
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data(changed.utf8)), token)
        }
        XCTAssertThrowsError(try request(sequence: 0))
    }

    func testRejectMalformedNonceAndUUID() throws {
        let original = try json(request())
        for value in [String(repeating: "a", count: 63), String(repeating: "a", count: 65),
                      String(repeating: "AB", count: 32), String(repeating: "g", count: 64)] {
            XCTAssertThrowsError(try request(nonce: value))
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(
                Data(original.replacingOccurrences(of: nonce, with: value).utf8)))
        }
        // Include hexadecimal letters so the uppercase test is meaningful.
        let id = UUID(uuidString: "abcdefab-abcd-4abc-8abc-abcdefabcdef")!
        let input = try json(request(requestID: id))
        let valid = id.uuidString.lowercased()
        for value in [valid.uppercased(), valid.replacingOccurrences(of: "-", with: ""),
                      "g" + String(valid.dropFirst()), String(valid.dropLast())] {
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(
                Data(input.replacingOccurrences(of: valid, with: value).utf8)))
        }
    }

    func testRejectAmbiguousFieldsAndGrammar() throws {
        let original = try json(request())
        let invalid = [
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2.0"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2e0"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":true"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":"2""#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2,"version":2"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2,"\u0076ersion":2"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":{"x":"a","\u0078":"b"}"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":null"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":[]"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":{"x":{"x":{"x":{"x":{}}}}}"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":{"x":"\q"}"#),
            original.replacingOccurrences(of: #""arguments":{}"#, with: #""arguments":{"x":"y"}"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2,"verified":"true""#),
            original.replacingOccurrences(of: "syntheticStatus", with: "nativeWrite"),
            original + "x",
            original + "{}",
            String(original.dropLast()) + ",}"
        ]
        for value in invalid {
            XCTAssertNotEqual(value, original)
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data(value.utf8)), value)
        }
        XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data([0xff, 0xfe, 0x00])))
        XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data()))
        let tooMany = (0..<33).map { "\"k\($0)\":\"x\"" }.joined(separator: ",")
        XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data(("{"+tooMany+"}").utf8)))
    }

    func testCommandArgumentSchemasAreClosed() throws {
        let mock = try json(request(.mockOperation(.hysteresis)))
        let history = try json(request(.recoveryLookup(operationID)))
        for value in [
            mock.replacingOccurrences(of: #""scenario":"hysteresis""#, with: #""scenario":"unknown""#),
            mock.replacingOccurrences(of: #""arguments":{"scenario":"hysteresis"}"#, with: #""arguments":{}"#),
            history.replacingOccurrences(of: #""operationID":"33333333-3333-4333-8333-333333333333""#,
                                         with: #""operationID":"not-a-uuid""#)
        ] {
            XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(Data(value.utf8)))
        }
    }

    func testRequestByteBoundaryAndWhitespace() throws {
        let original = try request()
        let data = try OfflineIPCCodec.encodeRequest(original)
        var padded = data
        padded.append(Data(repeating: 32, count: OfflineIPCVersion2.maximumRequestBytes - data.count))
        XCTAssertEqual(try OfflineIPCCodec.decodeRequest(padded), original)
        padded.append(32)
        XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(padded)) {
            XCTAssertEqual($0 as? OfflineIPCError, .tooLarge)
        }
    }

    func testIndependentGoldenIntentVectors() throws {
        // Generated independently with Python uuid.UUID.bytes,
        // struct.pack(">H", 2), struct.pack(">Q", 1), hashlib.sha256.
        let prefix = "43686172676547756172642f6f7065726174696f6e2f763200000211111111111141118111111111111111222222222222422282222222222222220000000000000001"
        let vectors: [(OfflineIPCCommand, String, String)] = [
            (.syntheticStatus, "01", "2b937e376ac6e72f78813f53a9b2c3ebbcb8cf27421f2c610f4a662b9d0c468f"),
            (.mockOperation(.hysteresis), "0201", "17328c2579e41e7f5d0e9dc9d073768d914d2924a2d2e48b12f6b4d2b0c33275"),
            (.recoveryLookup(operationID), "0333333333333343338333333333333333",
             "86ac52464d92975df78901f8426b55edee25e551be105677f9dc13e30e71ed95")
        ]
        for (command, suffix, digest) in vectors {
            let value = try request(command)
            XCTAssertEqual(hex(value.canonicalIntent()), prefix + suffix)
            XCTAssertEqual(hex(value.operationDigest()), digest)
        }
    }

    func testCanonicalIntentIndependentOfWireOrderAndNonce() throws {
        let base = try request()
        let reordered = """
        { "version": 2, "sequence": "1", "nonce": "\(nonce)",
          "sessionID": "\(sessionID.uuidString.lowercased())", "arguments": {},
          "command": "syntheticStatus", "requestID": "\(requestID.uuidString.lowercased())" }
        """
        let decoded = try OfflineIPCCodec.decodeRequest(Data(reordered.utf8))
        XCTAssertEqual(decoded, base)
        XCTAssertEqual(decoded.operationDigest(), base.operationDigest())
        XCTAssertEqual(try request(nonce: String(repeating: "cd", count: 32)).operationDigest(),
                       base.operationDigest())
        let changed = try [
            request(sequence: 2), request(requestID: operationID), request(sessionID: operationID),
            request(.mockOperation(.hysteresis)), request(.recoveryLookup(operationID))
        ]
        for value in changed { XCTAssertNotEqual(value.operationDigest(), base.operationDigest()) }
        XCTAssertNotEqual(try request(.mockOperation(.hysteresis)).operationDigest(),
                          try request(.mockOperation(.sleepWake)).operationDigest())
        XCTAssertNotEqual(try request(.recoveryLookup(operationID)).operationDigest(),
                          try request(.recoveryLookup(sessionID)).operationDigest())
    }

    func testV1AndV2RemainIncompatible() throws {
        let old = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
        XCTAssertThrowsError(try OfflineIPCCodec.decodeRequest(old))
        let modern = try OfflineIPCCodec.encodeRequest(request())
        if case .request = IPCRequestCodec.decode(modern) {
            XCTFail("Legacy decoder accepted v2")
        }
        if case .request = IPCRequestCodec.decode(old) {} else {
            XCTFail("Legacy request no longer decodes")
        }
    }

    func testReplyCorrelationAndAllowedResults() throws {
        let value = try request()
        let reply = try OfflineIPCReply(for: value, result: .syntheticStatus)
        let data = try OfflineIPCCodec.encodeReply(reply)
        XCTAssertEqual(try OfflineIPCCodec.decodeReply(data, for: value), reply)
        XCTAssertFalse(reply.executionAuthorized)
        for other in try [request(sequence: 2), request(requestID: operationID),
                          request(sessionID: operationID), request(.mockOperation(.hysteresis))] {
            XCTAssertThrowsError(try OfflineIPCCodec.decodeReply(data, for: other))
        }
        let original = String(decoding: data, as: UTF8.self)
        for changed in [
            original.replacingOccurrences(of: "syntheticStatus", with: "verified"),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":1"#),
            original.replacingOccurrences(of: #""version":2"#, with: #""version":2,"executionAuthorized":true"#)
        ] {
            XCTAssertThrowsError(try OfflineIPCCodec.decodeReply(Data(changed.utf8), for: value))
        }
        XCTAssertThrowsError(try OfflineIPCReply(for: value, result: .mockCompleted))
        var padded = data
        padded.append(Data(repeating: 32, count: OfflineIPCVersion2.maximumResponseBytes - data.count))
        XCTAssertEqual(try OfflineIPCCodec.decodeReply(padded, for: value), reply)
        padded.append(32)
        XCTAssertThrowsError(try OfflineIPCCodec.decodeReply(padded, for: value)) {
            XCTAssertEqual($0 as? OfflineIPCError, .tooLarge)
        }
    }
}
