import Foundation
import Security

protocol PairingStorage {
    func load() throws -> CompanionLink?
    func save(_ link: CompanionLink) throws
    func forget() throws
}

struct PairingKeychain: PairingStorage {
    enum Failure: LocalizedError {
        case inaccessible, invalid
        var errorDescription: String? {
            switch self {
            case .inaccessible: return "Couldn’t access the pairing in Keychain. Unlock your device and try again."
            case .invalid: return "The saved pairing is unreadable. Forget it and pair again."
            }
        }
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "com.jiaantan.XcodeRunner.companion",
         kSecAttrAccount: "pairing-v1",
         kSecAttrSynchronizable: false]
    }

    func load() throws -> CompanionLink? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.inaccessible }
        guard let data = result as? Data,
              let link = CompanionLink(code: String(decoding: data, as: UTF8.self)) else { throw Failure.invalid }
        return link
    }

    // Never silently replace a pairing. Forgetting it is an explicit action.
    func save(_ link: CompanionLink) throws {
        var attributes = query
        attributes[kSecAttrLabel] = "XcodeRunner Companion"
        attributes[kSecValueData] = Data(link.code.utf8)
        #if os(iOS)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw Failure.inaccessible }
    }

    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.inaccessible }
    }
}

#if os(macOS)
/// Only the short-lived invitation goes on screen. The saved link is sent over
/// the invitation's authenticated connection, never in the Bonjour record.
@MainActor
final class CompanionPairing {
    private let storage: any PairingStorage
    let link: CompanionLink
    private(set) var paired: Bool
    private(set) var invitation: CompanionLink?

    init(storage: any PairingStorage) throws {
        self.storage = storage
        let saved = try storage.load()
        paired = saved != nil
        link = saved ?? CompanionLink()
    }

    func invite() -> CompanionLink {
        let code = CompanionLink()
        invitation = code
        return code
    }

    func cancelInvitation() { invitation = nil }

    func claim(_ request: CompanionRequest, invitationID: String) throws -> CompanionReply? {
        guard request.action == .pair, invitation?.name == invitationID else { return nil }
        if !paired {
            try storage.save(link)
            paired = true
        }
        // Consume before yielding to another request, even if delivery later fails.
        cancelInvitation()
        return CompanionReply(pairingCode: link.code)
    }
}
#endif
