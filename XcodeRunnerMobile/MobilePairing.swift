import Foundation
import Observation

@MainActor @Observable
final class MobilePairing {
    private let storage: any PairingStorage
    private(set) var link: CompanionLink?
    private(set) var restored = false
    private(set) var disconnected = false
    var error: String?

    init(storage: any PairingStorage = PairingKeychain()) { self.storage = storage }

    func restore() {
        guard !restored else { return }
        do {
            link = try storage.load()
            restored = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func accept(_ reply: CompanionReply) throws {
        guard restored, link == nil, reply.error == nil, let code = reply.pairingCode,
              let trusted = CompanionLink(code: code) else { throw PairingKeychain.Failure.invalid }
        try storage.save(trusted)
        link = trusted
    }

    func disconnect() { disconnected = true }
    func reconnect() { disconnected = false }

    func forget() {
        do {
            try storage.forget()
            link = nil
            disconnected = false
            restored = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
