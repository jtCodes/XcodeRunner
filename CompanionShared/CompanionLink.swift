import Foundation
import Network
import CryptoKit
import Security

/// A pairing or invitation. Only its independent service name is advertised.
struct CompanionLink: Sendable {
    static let type = "_xcrgit._tcp"
    let name: String
    private let key: Data

    init() {
        name = UUID().uuidString
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    var code: String { "xcr1.\(name).\(key.base64EncodedString())" }

    init?(code: String) {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ".")
        guard parts.count == 3, parts[0] == "xcr1", let id = UUID(uuidString: parts[1]),
              let data = Data(base64Encoded: parts[2]), data.count == 32 else { return nil }
        name = id.uuidString
        key = data
    }

    var endpoint: NWEndpoint { .service(name: name, type: Self.type, domain: "local.", interface: nil) }

    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(name.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        // Every request must authenticate with this session's current pairing key.
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        let suiteID = tls_ciphersuite_t.RawValue(TLS_PSK_WITH_AES_128_GCM_SHA256)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suiteID)!)
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }

    func request(_ request: CompanionRequest) async throws -> CompanionReply {
        try await NWConnection(to: endpoint, using: parameters()).exchange(request)
    }
}

// One length-prefixed request and one reply per TLS connection. Never retry a write.
extension NWConnection {
    func exchange(_ request: CompanionRequest) async throws -> CompanionReply {
        return try await withTaskCancellationHandler {
            start(queue: .global(qos: .userInitiated))
            let timeout = Task {
                try await Task.sleep(for: .seconds(10))
                self.cancel()
            }
            defer { timeout.cancel(); cancel() }
            try await sendPacket(request)
            timeout.cancel()
            let responseTimeout = Task {
                try await Task.sleep(for: .seconds(140))
                self.cancel()
            }
            defer { responseTimeout.cancel() }
            return try await readPacket(CompanionReply.self, limit: 8_388_608)
        } onCancel: { self.cancel() }
    }

    func sendPacket<T: Encodable>(_ value: T) async throws {
        let body = try JSONEncoder().encode(value)
        var length = UInt32(body.count).bigEndian
        var packet = withUnsafeBytes(of: &length) { Data($0) }
        packet.append(body)
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            send(content: packet, completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) } else { resume.resume() }
            })
        }
    }

    func readPacket<T: Decodable>(_ type: T.Type, limit: Int) async throws -> T {
        let size = try await readBytes(4).reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        let data = try await readBytes(size)
        return try JSONDecoder().decode(type, from: data)
    }

    private func readBytes(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { resume in
                receive(minimumIncompleteLength: 1, maximumLength: min(count - data.count, 65536)) { bytes, _, _, error in
                    if let error { resume.resume(throwing: error) }
                    else if let bytes, !bytes.isEmpty { resume.resume(returning: bytes) }
                    else { resume.resume(throwing: URLError(.networkConnectionLost)) }
                }
            }
            data.append(chunk)
        }
        return data
    }
}
