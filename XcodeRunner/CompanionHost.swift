import Foundation
import Combine
import Network

@MainActor
final class CompanionHost: ObservableObject {
    @Published private(set) var roots: [UUID: String] = [:] {
        didSet { if roots != oldValue { permissionID = UUID() } }
    }
    var sharing: Bool { !roots.isEmpty }
    @Published private(set) var ready = false
    @Published private(set) var invitation: CompanionLink?
    @Published private(set) var paired = false
    @Published private(set) var lastContact: Date?
    @Published private(set) var error: String?
    @Published var writable = false {
        didSet { if writable != oldValue { permissionID = UUID() } }
    }
    private var permissionID = UUID()
    private let storage: any PairingStorage
    private let makeListener: (CompanionLink) throws -> NWListener
    private var session: CompanionPairing?
    private var listener: NWListener?
    private var invitationListener: NWListener?
    private var expiry: Task<Void, Never>?
    private var connections: [UUID: NWConnection] = [:]

    init(storage: any PairingStorage = PairingKeychain(),
         makeListener: @escaping (CompanionLink) throws -> NWListener = CompanionHost.localListener) {
        self.storage = storage
        self.makeListener = makeListener
    }

    nonisolated private static func localListener(_ link: CompanionLink) throws -> NWListener {
        let parameters = link.parameters()
        parameters.acceptLocalOnly = true
        let server = try NWListener(using: parameters)
        server.service = .init(name: link.name, type: CompanionLink.type)
        return server
    }

    func share(_ id: UUID, store: any CompanionStore) {
        guard roots[id] == nil, let root = store.gitSnapshots[id]?.repository else { return }
        if sharing { roots[id] = root }
        else { start(store: store, roots: [id: root]) }
    }

    func unshare(_ id: UUID) {
        guard roots[id] != nil else { return }
        if roots.count == 1 { stop() }
        else { roots[id] = nil }
    }

    func start(store: any CompanionStore, roots: [UUID: String]) {
        guard !sharing, !roots.isEmpty else { return }
        do {
            let session = try CompanionPairing(storage: storage)
            self.session = session
            paired = session.paired
            self.roots = roots
            error = nil
            listener = try listen(session.link, session: session) { [weak self, weak store] request in
                guard let self, let store, self.session === session else { return nil }
                self.lastContact = Date()
                let permissionID = self.permissionID
                let result = try await store.companionReply(request, roots: self.roots, writable: self.writable) {
                    self.session === session && self.permissionID == permissionID
                }
                // A checkout may have been unshared while Git was preparing a diff.
                guard self.session === session, self.permissionID == permissionID else {
                    throw CompanionGit.Failure.unavailable
                }
                return result
            }
            if !paired { invite() }
        } catch { stop(); self.error = error.localizedDescription }
    }

    func invite() {
        guard let session, invitationListener == nil else { return }
        let code = session.invite()
        error = nil
        do {
            invitationListener = try listen(code, session: session, isInvitation: true) { [weak self] request in
                guard let self, self.session === session else { return nil }
                do {
                    guard let reply = try session.claim(request, invitationID: code.name) else { return nil }
                    self.paired = true
                    self.cancelInvitation()
                    return reply
                } catch {
                    self.error = error.localizedDescription
                    return CompanionReply(error: "Couldn’t save the pairing on your Mac. Check XcodeRunner and try again.")
                }
            }
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self?.cancelInvitation()
            }
        } catch { cancelInvitation(); self.error = error.localizedDescription }
    }

    func cancelInvitation() {
        expiry?.cancel()
        expiry = nil
        session?.cancelInvitation()
        invitationListener?.cancel()
        invitationListener = nil
        invitation = nil
    }

    private func listen(_ link: CompanionLink, session: CompanionPairing, isInvitation: Bool = false,
                        reply: @escaping @MainActor (CompanionRequest) async throws -> CompanionReply?) throws -> NWListener {
        let server = try makeListener(link)
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.session === session,
                      !isInvitation || session.invitation?.name == link.name else { return }
                switch state {
                case .ready:
                    if isInvitation { self.invitation = link } else { self.ready = true }
                    self.error = nil
                case .failed(let error):
                    if isInvitation { self.cancelInvitation() } else { self.stop() }
                    self.error = error.localizedDescription
                case .waiting(let error):
                    if isInvitation { self.invitation = nil } else { self.ready = false }
                    self.error = error.localizedDescription
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self, connection] in
                guard let self, self.session === session, self.connections.count < 6 else {
                    connection.cancel()
                    return
                }
                let id = UUID()
                self.connections[id] = connection
                connection.start(queue: .global(qos: .userInitiated))
                defer { self.connections[id] = nil; connection.cancel() }
                let timeout = Task {
                    try await Task.sleep(for: .seconds(10))
                    connection.cancel()
                }
                defer { timeout.cancel() }
                do {
                    let request = try await connection.readPacket(CompanionRequest.self, limit: 65_536)
                    timeout.cancel()
                    // The saved link survives a restart. Authorization belongs to this session only.
                    guard self.session === session else { return }
                    let response: CompanionReply
                    do {
                        guard let result = try await reply(request) else { return }
                        response = result
                    } catch {
                        response = CompanionReply(error: (error as? CompanionGit.Failure ?? .failed).localizedDescription)
                    }
                    guard self.session === session else { return }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak connection] in connection?.cancel() }
                    try await connection.sendPacket(response)
                } catch { connection.cancel() }
            }
        }
        server.start(queue: .global(qos: .utility))
        return server
    }

    func stop() {
        cancelInvitation()
        session = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        roots = [:]
        writable = false
        ready = false
        lastContact = nil
        error = nil
    }

    func forgetDevices() {
        stop()
        do {
            try storage.forget()
            paired = false
        } catch { self.error = error.localizedDescription }
    }
}

