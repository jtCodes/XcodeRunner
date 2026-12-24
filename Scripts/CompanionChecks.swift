import Foundation
import Network

private final class PairingFixture: PairingStorage {
    var code: String?
    var locked = false
    func load() throws -> CompanionLink? {
        if locked { throw PairingKeychain.Failure.inaccessible }
        return code.flatMap(CompanionLink.init(code:))
    }
    func save(_ link: CompanionLink) throws {
        guard !locked, code == nil else { throw PairingKeychain.Failure.inaccessible }
        code = link.code
    }
    func forget() throws {
        if locked { throw PairingKeychain.Failure.inaccessible }
        code = nil
    }
}

@MainActor private final class CompanionFixture: CompanionStore {
    var sortedProjects: [TrackedProject] = []
    var gitSnapshots: [UUID: GitChanges.Snapshot] = [:]
    var gitRevisions: [UUID: UUID] = [:]
    var actions: [GitAction] = []
    var performInTemporaryRepository = false
    var busy = false
    var scans = [Set<UUID>]()
    func refreshCompanionProjects(_ ids: Set<UUID>) async {
        scans.append(ids)
        for project in sortedProjects where ids.contains(project.id) {
            gitSnapshots[project.id] = try? await GitChanges.read(root: project.rootPath)
        }
    }
    func canEditGit(_ id: UUID) -> Bool { !busy }
    func performGit(_ action: GitAction, for id: UUID, snapshot: GitChanges.Snapshot) async -> Bool {
        actions.append(action)
        if performInTemporaryRepository {
            do {
                try await GitRepository(snapshot: snapshot).perform(action)
                gitSnapshots[id] = try await GitChanges.read(root: snapshot.repository)
                gitRevisions[id] = UUID()
            } catch { return false }
        }
        return true
    }
}

extension RegressionChecks {
    @MainActor private static func sharingChecks(snapshot: GitChanges.Snapshot) async throws {
        let store = CompanionFixture()
        let a = TrackedProject(containerPath: "One.xcodeproj", rootPath: snapshot.repository)
        let b = TrackedProject(containerPath: "Two.xcodeproj", rootPath: snapshot.repository)
        store.sortedProjects = [a, b]
        store.gitSnapshots = [a.id: snapshot, b.id: snapshot]
        let storage = PairingFixture()
        let paired = CompanionLink()
        try storage.save(paired)
        var servers = [NWListener]()
        let host = CompanionHost(storage: storage) { link in
            let parameters = link.parameters()
            parameters.requiredInterfaceType = .loopback
            parameters.acceptLocalOnly = true
            let listener = try NWListener(using: parameters)
            servers.append(listener)
            return listener
        }
        defer { host.stop() }
        func request(_ action: CompanionRequest.Action, project: UUID? = nil) async throws -> CompanionReply {
            for _ in 0..<50 where !host.ready { try await Task.sleep(for: .milliseconds(100)) }
            guard host.ready, let port = servers.last?.port else { throw RunnerError.message("Sharing failed to start") }
            let connection = NWConnection(host: .ipv4(.loopback), port: port, using: paired.parameters())
            return try await connection.exchange(CompanionRequest(action: action, project: project))
        }
        host.share(a.id, store: store)
        let first = try await request(.projects)
        try require(first.projects?.map(\.id) == [a.id] && !host.writable, "Toolbar shares only the chosen project")
        host.writable = true
        host.share(b.id, store: store)
        let both = try await request(.projects)
        try require(both.projects?.map(\.id) == [a.id, b.id], "Add a second project without restarting sharing")
        host.unshare(a.id)
        let blocked = try await request(.status, project: a.id)
        let remaining = try await request(.status, project: b.id)
        try require(blocked.error != nil && remaining.status?.writable == true && servers.count == 1,
                    "Stop access to one project while keeping the other on the same listener")
        host.unshare(b.id)
        try require(!host.sharing && !host.ready && !host.writable && storage.code == paired.code,
                    "Removing the last project stops sharing and keeps pairing")
        host.share(b.id, store: store)
        let restarted = try await request(.status, project: b.id)
        try require(restarted.status?.writable == false && servers.count == 2 && host.invitation == nil,
                    "Resume sharing with the saved pairing and review-only access")
        print("PASS: per-project companion sharing, revocation and restart over loopback")
    }

    // Called with the isolated two-file checkout in GitWorkflowChecks.
    @MainActor static func companionCommitChecks(snapshot: GitChanges.Snapshot) async throws {
        let project = TrackedProject(containerPath: "Demo.xcodeproj", rootPath: snapshot.repository)
        let store = CompanionFixture()
        store.sortedProjects = [project]
        store.gitSnapshots[project.id] = snapshot
        store.performInTemporaryRepository = true
        let roots = [project.id: snapshot.repository]
        let review = ReviewState()
        func refresh(writable: Bool) async throws -> CompanionReply.Status {
            await review.update(.repository(project.id, history: false), visit: false) { request in
                try await store.companionReply(request, roots: roots, writable: writable) { true }
            }
            guard let status = review.reply?.status, status.writable == writable, review.error == nil else {
                throw RunnerError.message("A permission change must invalidate the cached status")
            }
            return status
        }
        func send(_ action: CompanionRequest.Action, _ status: CompanionReply.Status) async throws {
            let payload = CompanionRequest(action: action, project: project.id, revision: status.revision)
            let decoded = try JSONDecoder().decode(CompanionRequest.self, from: JSONEncoder().encode(payload))
            _ = try await store.companionReply(decoded, roots: roots, writable: true) { true }
        }
        func toggle(_ status: CompanionReply.Status, filter: String = "") async throws {
            guard let action = status.selectionAction(for: status.visibleIndices(matching: filter)) else {
                throw RunnerError.message("Missing bulk selection")
            }
            try await send(action, status)
        }
        let locked = try await refresh(writable: false)
        try require(locked.selectionAction(for: [0, 1]) == nil, "Review only has no staging action")
        let initial = try await refresh(writable: true)
        try await toggle(initial, filter: "OTHER")
        let filtered = try await refresh(writable: true)
        try require(filtered.files.filter(\.staged).map(\.path) == ["other.swift"], "Select only matching files")
        try await toggle(filtered)
        let all = try await refresh(writable: true)
        try require(all.files.filter(\.staged).count == 2, "Select All stages remaining changes")
        try await toggle(all)
        let cleared = try await refresh(writable: true)
        try require(!cleared.files.contains(where: \.staged), "Deselect All clears the selection")
        try await toggle(cleared)
        let staged = try await refresh(writable: true)
        try await send(.commit("Initial", "Body"), staged)
        let committed = try await refresh(writable: true)
        try require(committed.files.isEmpty && store.gitSnapshots[project.id]?.head != nil, "Commit the selected files")
        _ = try await refresh(writable: false)
        print("PASS: live Git permissions, filtered selection, select all, deselect all and companion commit")
    }

    @MainActor private static func savedPairingChecks() throws {
        let mac = PairingFixture()
        let phone = PairingFixture()
        let session = try CompanionPairing(storage: mac)
        let mobile = MobilePairing(storage: phone)
        mobile.restore()
        try require(mobile.restored && mobile.link == nil && !session.paired, "First launch requires pairing")
        let cancelled = session.invite()
        session.cancelInvitation()
        let request = CompanionRequest(action: .pair)
        let code = session.invite()
        let expired = try session.claim(request, invitationID: cancelled.name)
        let read = try session.claim(.init(action: .projects), invitationID: code.name)
        try require(expired == nil && read == nil && mac.code == nil, "Cancelled codes and project reads cannot pair")
        mac.locked = true
        do {
            _ = try session.claim(request, invitationID: code.name)
            throw RunnerError.message("Pairing must fail if the Mac cannot save the key")
        } catch PairingKeychain.Failure.inaccessible {}
        mac.locked = false
        guard let reply = try session.claim(request, invitationID: code.name) else {
            throw RunnerError.message("Pairing did not return a link")
        }
        let replay = try session.claim(request, invitationID: code.name)
        try require(replay == nil && session.invitation == nil && mac.code != code.code, "Single-use code is separate from saved link")
        try mobile.accept(JSONDecoder().decode(CompanionReply.self, from: JSONEncoder().encode(reply)))
        mobile.disconnect()
        try require(mobile.disconnected && phone.code == mac.code, "Disconnect keeps the pairing")
        let reopened = MobilePairing(storage: phone)
        let restarted = try CompanionPairing(storage: mac)
        phone.locked = true
        reopened.restore()
        try require(!reopened.restored && reopened.error != nil, "A locked Keychain is not an unpaired device")
        phone.locked = false
        reopened.restore()
        try require(restarted.paired && restarted.invitation == nil && !reopened.disconnected &&
                    reopened.link?.code == restarted.link.code, "Both apps reconnect after restart without a new code")
        let another = restarted.invite()
        let extra = try restarted.claim(request, invitationID: another.name)
        try require(extra?.pairingCode == reopened.link?.code, "Pairing another device keeps the first pairing valid")
        reopened.forget()
        try require(reopened.link == nil && phone.code == nil && mac.code != nil, "Forget Mac is local")
        try mac.forget()
        let reset = try CompanionPairing(storage: mac)
        try require(!reset.paired && reset.link.code != restarted.link.code, "Revocation replaces the trusted link")
        print("PASS: one-time invitations, saved pairing, restart, locked storage and revocation")
    }

    @MainActor static func companionChecks(snapshot: GitChanges.Snapshot) async throws {
        try savedPairingChecks()
        try await sharingChecks(snapshot: snapshot)
        let session = CompanionLink()
        try require(CompanionLink(code: session.code)?.code == session.code &&
                    CompanionLink(code: "xcr1.\(session.name).bad") == nil, "Only accept well-formed session codes")
        try await companionTransportCheck(session)
        let project = TrackedProject(containerPath: "Demo.xcodeproj", rootPath: snapshot.repository)
        let privateProject = TrackedProject(containerPath: "Private.xcodeproj", rootPath: snapshot.repository)
        let store = CompanionFixture()
        store.sortedProjects = [project, privateProject]
        store.gitSnapshots = [project.id: snapshot, privateProject.id: snapshot]
        let token = UUID()
        store.gitRevisions[project.id] = token
        let roots = [project.id: snapshot.repository]
        func request(_ action: CompanionRequest.Action, write: Bool = false, id: UUID? = nil,
                     revision: UUID? = nil, active: Bool = true) async throws -> CompanionReply {
            let payload = CompanionRequest(action: action, project: id ?? project.id, revision: revision ?? token)
            let decoded = try JSONDecoder().decode(CompanionRequest.self, from: JSONEncoder().encode(payload))
            let reply = try await store.companionReply(decoded, roots: roots, writable: write) { active }
            let encoded = try JSONEncoder().encode(reply)
            return try JSONDecoder().decode(CompanionReply.self, from: encoded)
        }
        func refused(_ action: CompanionRequest.Action, _ reason: CompanionGit.Failure,
                     write: Bool = true, id: UUID? = nil, revision: UUID? = nil, active: Bool = true) async throws {
            do { _ = try await request(action, write: write, id: id, revision: revision, active: active) }
            catch let error as CompanionGit.Failure where error == reason { return }
            throw RunnerError.message("Unexpected companion access")
        }
        let visible = try await request(.projects)
        try require(visible.projects?.map(\.id) == [project.id], "Only explicitly shared projects are listed")
        let status = try await request(.status)
        try require(status.status?.writable == false && status.status?.revision == token, "Review-only status")
        let diff = try await request(.diff("other.swift", .all))
        try require(diff.patch?.contains("+other") == true, "Review a live untracked file")
        try await refused(.status, .unavailable, id: privateProject.id)
        try await refused(.pair, .unavailable)
        try await refused(.projects, .unavailable, active: false)
        try await refused(.diff("../outside", .all), .stale)
        try await refused(.commit("Invalid", ""), .denied, write: false)
        try await refused(.setStaged(true, indices: [0]), .denied, write: false)
        try await refused(.setStaged(true, indices: [0, 0]), .stale)
        try await refused(.setStaged(true, indices: [0, -1]), .stale)
        try await refused(.setStaged(true, indices: [0]), .stale, revision: UUID())
        try await refused(.stage("other.swift"), .stale, revision: UUID())
        try await refused(.stage("outside.swift"), .stale)
        try await refused(.fetch("unlisted"), .stale)
        store.busy = true
        try await refused(.stage("other.swift"), .busy)
        store.busy = false
        try require(store.actions.isEmpty, "Rejected requests never reach Git")
        _ = try await request(.stage("other.swift"), write: true)
        guard case .stage(let files) = store.actions.first, files.map(\.path) == ["other.swift"] else {
            throw RunnerError.message("Expected a single file from the Mac snapshot")
        }
        let additional = URL(fileURLWithPath: snapshot.repository).appendingPathComponent("after-review.txt")
        try Data("new".utf8).write(to: additional)
        defer { try? FileManager.default.removeItem(at: additional) }
        try await refused(.stage("other.swift"), .stale)
        try require(store.actions.count == 1, "A changed checkout invalidates the reviewed state")
        let review = ReviewState()
        func update(_ target: ReviewTarget, visit: Bool) async {
            await review.update(target, visit: visit) { request in
                try await store.companionReply(request, roots: roots, writable: false) { true }
            }
        }
        let changes = ReviewTarget.repository(project.id, history: false)
        await update(.projects, visit: true)
        try require(review.reply?.projects?.first?.count == snapshot.changes.count + 1 &&
                    store.scans == [[project.id]], "Returning to Projects scans only shared checkouts")
        await update(changes, visit: true)
        try require(review.reply?.status?.files.contains(where: { $0.path == "after-review.txt" }) == true,
                    "A visit sees edits made before a watcher fired")
        let file = ReviewTarget.file(project.id, "after-review.txt", .all)
        await update(file, visit: true)
        try require(review.reply?.patch?.contains("+new") == true, "Review a new file")
        let previousID = review.reply?.snapshotID
        await update(file, visit: false)
        try require(store.scans.count == 3 && review.reply?.snapshotID == previousID && review.lines != nil,
                    "An unchanged poll preserves the displayed diff without rescanning")
        try Data("now".utf8).write(to: additional)
        await update(file, visit: true)
        try require(review.reply?.patch?.contains("+now") == true && review.reply?.snapshotID != previousID,
                    "Returning to a diff refreshes edits with unchanged path, size and status")
        await review.update(file, visit: true) { _ in throw URLError(.notConnectedToInternet) }
        try require(review.error != nil, "An offline visit marks the review unavailable")
        await update(file, visit: false)
        try require(review.error == nil && store.scans.count == 5, "Recovery requests a fresh scan")
        await review.update(file, visit: true) { _ in
            await update(changes, visit: true)
            return CompanionReply(patch: "late response")
        }
        try require(review.reply?.status != nil && review.lines == nil, "An older response cannot overwrite a newer visit")
        try require(store.actions.count == 1, "Review refreshes never replay writes")
        print("PASS: companion pairing format, project access, diffs, write permissions and stale checkout protection")
    }

    // Use a loopback-only listener without Bonjour. Exercise the same client process
    // before and after successful requests to catch accidental TLS session reuse.
    private static func companionTransportCheck(_ session: CompanionLink) async throws {
        let parameters = session.parameters()
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            _ = Task {
                defer { connection.cancel() }
                _ = try await connection.readPacket(CompanionRequest.self, limit: 65_536)
                try await connection.sendPacket(CompanionReply(patch: String(repeating: "x", count: 205_000)))
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        for _ in 0..<50 where listener.port?.rawValue ?? 0 == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let port = listener.port, port.rawValue != 0 else { throw RunnerError.message("Loopback listener unavailable") }
        let other = CompanionLink()
        let invalidCode = other.code.replacingOccurrences(of: other.name, with: session.name)
        for valid in [false, true, false, true, true, false] {
            let peer = CompanionLink(code: valid ? session.code : invalidCode)!
            let connection = NWConnection(host: .ipv4(.loopback), port: port, using: peer.parameters())
            let reply: CompanionReply
            do { reply = try await connection.exchange(CompanionRequest(action: .projects)) }
            catch let error as NWError {
                guard !valid, case .tls = error else { throw error }
                continue
            }
            try require(valid && reply.patch?.count == 205_000, "Every companion request requires the current session key")
        }
    }
}
