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

@MainActor private final class CompanionFixture: CompanionRunStore {
    var sortedProjects: [TrackedProject] = []
    var gitSnapshots: [UUID: GitChanges.Snapshot] = [:]
    var gitRevisions: [UUID: UUID] = [:]
    var actions: [GitAction] = []
    var performInTemporaryRepository = false
    var testTrash: URL?
    var busy = false
    var scans = [Set<UUID>]()
    var destinations = [RunDestination]()
    var deviceScans = 0
    var operation: UUID?
    var buildReport: CompanionBuildReport?
    func companionBuildReport(for project: TrackedProject) -> CompanionBuildReport? { buildReport }
    var uploads: [UUID] = []
    func canArchive(_ project: TrackedProject) -> Bool { !busy && operation == nil }
    func prepareUpload(_ project: TrackedProject) async throws -> TestFlightPlan {
        .init(projectID: project.id, settings: TestFlightSettings(), team: "TEAM",
              preview: .init(id: UUID(), scheme: project.scheme, configuration: "Release",
                             bundleID: "com.example.demo", version: "1.2", build: "3"))
    }
    func startUpload(_ plan: TestFlightPlan) -> Bool {
        uploads.append(plan.projectID)
        operation = UUID()
        return true
    }
    var runs: [String] = []
    var stops = 0
    func refreshCompanionDevices() async { deviceScans += 1 }
    func companionRunInfo(_ project: TrackedProject) -> CompanionRunInfo {
        .init(operation: operation, status: operation == nil ? .ready : .building, busy: operation != nil,
              stopLabel: operation == nil ? nil : "Stop", canRun: operation == nil, canLaunch: false)
    }
    func startCompanionRun(_ project: TrackedProject, launchOnly: Bool) {
        runs.append(project.destinationID)
        operation = UUID()
        if let i = sortedProjects.firstIndex(where: { $0.id == project.id }) { sortedProjects[i] = project }
    }
    func stop(_ project: TrackedProject) { stops += 1; operation = nil }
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
                var repo = GitRepository(snapshot: snapshot)
                // Never move test files to the user's Trash.
                let trash = testTrash
                repo.trash = { file in
                    guard let trash else { throw RunnerError.message("Unexpected trash operation") }
                    try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent(file.lastPathComponent))
                }
                try await repo.perform(action)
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
        func request(_ action: CompanionRequest.Action, project: UUID? = nil, revision: UUID? = nil,
                     rescan: Bool = false) async throws -> CompanionReply {
            for _ in 0..<50 where !host.ready { try await Task.sleep(for: .milliseconds(100)) }
            guard host.ready, let port = servers.last?.port else { throw RunnerError.message("Sharing failed to start") }
            let connection = NWConnection(host: .ipv4(.loopback), port: port, using: paired.parameters())
            return try await connection.exchange(CompanionRequest(action: action, project: project, revision: revision, rescan: rescan))
        }
        host.share(a.id, store: store)
        let first = try await request(.projects)
        try require(first.projects?.map(\.id) == [a.id] && !host.writable, "Toolbar shares only the chosen project")
        store.destinations = [
            .init(id: "local-device-id", name: "Phone", kind: .device, available: true, detail: "Paired"),
            .init(id: "offline", name: "Tablet", kind: .device, available: false, detail: "Unavailable"),
            .init(id: "sim", name: "Simulator", kind: .simulator, available: true, detail: "Booted")
        ]
        let devices = try await request(.deviceRun(.status), project: a.id, rescan: true)
        guard let state = devices.run, state.devices.count == 2 else { throw RunnerError.message("Expected two physical devices") }
        try require(state.target(nil) == nil && state.target(state.devices[0].id)?.canRun == true,
                    "Require a physical destination before a one-tap run")
        let json = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        try require(!json.contains("local-device-id") && !json.contains("Simulator") && store.deviceScans == 1,
                    "Return only physical devices with opaque identifiers")
        for action in [CompanionRequest.RunAction.start(UUID()), .start(state.devices[1].id), .launchAgain(state.devices[0].id)] {
            let refused = try await request(.deviceRun(action), project: a.id, revision: state.revision)
            try require(refused.error != nil && store.runs.isEmpty, "Reject invalid or unavailable device actions")
        }
        let start = CompanionRequest.Action.deviceRun(.start(state.devices[0].id))
        let started = try await request(start, project: a.id, revision: state.revision)
        try require(started.run?.target(nil)?.id == state.devices[0].id && started.run?.target(UUID()) == nil,
                    "Reuse the Mac selection without substituting for a missing explicit device")
        try require(store.runs == ["local-device-id"] && started.run?.stopLabel != nil, "Start the selected physical destination")
        let replay = try await request(start, project: a.id, revision: state.revision)
        try require(replay.error != nil && store.runs.count == 1, "Do not repeat a run")
        store.operation = UUID()
        let stale = try await request(.deviceRun(.stop), project: a.id, revision: started.run?.revision)
        try require(stale.error != nil && store.stops == 0, "A stale stop cannot cancel another build")
        let newRun = try await request(.deviceRun(.status), project: a.id)
        _ = try await request(.deviceRun(.stop), project: a.id, revision: newRun.run?.revision)
        try require(store.stops == 1 && store.deviceScans == 1, "Poll and stop without repeating discovery")
        var parser = BuildOutputParser(progress: BuildProgress(phase: .building, reportTarget: "One · Debug · iOS device"))
        parser.consume("SwiftCompile /Sources/Example.swift\n")
        store.buildReport = CompanionBuildReport(project: a, status: .building, progress: parser.progress, diagnostics: [])
        let compiling = try await request(.deviceRun(.status), project: a.id)
        try require(compiling.run?.build?.title == "Building" &&
                    compiling.run?.build?.activity == "Compiling Swift · Example.swift" &&
                    compiling.run?.build?.issues.isEmpty == true, "Show current build activity before errors arrive")
        let diagnostic = "\(a.rootPath)/Sources/Example.swift:38:90: error: Cannot convert UInt32 to UInt16"
        parser.consume("export TOKEN=sensitive\n\(diagnostic)\n\(diagnostic)\nwarning: unrelated\n")
        parser.finish()
        store.buildReport = CompanionBuildReport(project: a, status: .failed, progress: parser.progress, diagnostics: parser.diagnostics)
        let failed = try await request(.deviceRun(.status), project: a.id)
        guard let report = failed.run?.build else { throw RunnerError.message("Missing build report") }
        try require(report.title == "Build failed" && report.issues.count == 1 && report.warnings == 1,
                    "Report one deduplicated error and one warning: \(report.text)")
        try require(report.target == "One · Debug · iOS device", "Keep build settings: \(report.target)")
        try require(report.text.contains("Sources/Example.swift:38:90: error: Cannot convert UInt32 to UInt16"),
                    "Copy compiler errors with relative locations: \(report.text)")
        try require(!report.text.contains(a.rootPath) && !report.text.contains("sensitive") && !report.text.contains("unrelated"),
                    "Exclude private locations, environment dumps and warning text")
        let fallback = BuildDiagnostic(severity: .error,
            message: "xcrun exited with status 1.\nexport PRIVATE=value\nERROR: Unable to install /Users/test/Product.app\nFailure Reason: Device locked")
        let failure = CompanionBuildReport(project: a, status: .failed, progress: BuildProgress(phase: .installing, errors: 1),
                                           diagnostics: [fallback])
        try require(failure.title == "Install failed" && failure.text.contains("Device locked") &&
                    !failure.text.contains("/Users/test") && !failure.text.contains("PRIVATE"), "Sanitize deployment failures")
        let batch = CompanionBuildReport(project: a, status: .failed, progress: BuildProgress(errors: 100),
                                         diagnostics: Array(repeating: fallback, count: 100))
        try require(batch.issues.count == 20 && batch.omitted == 80, "Bound large reports and show the omitted count")
        let longError = BuildDiagnostic(severity: .error,
            message: "Cannot download https://private.test/resource API_KEY=secret-value\nFailure Reason: " + String(repeating: "⚠️", count: 700))
        let large = CompanionBuildReport(project: a, status: .failed, progress: BuildProgress(errors: 10),
                                         diagnostics: Array(repeating: longError, count: 10))
        try require(large.issues.first?.message.hasPrefix("Cannot download [URL] [redacted]") == true &&
                    !large.text.contains("secret-value") && !large.text.contains("private.test") &&
                    !large.text.contains("�") && large.issues.reduce(0) { $0 + $1.message.utf8.count } <= 12_000 &&
                    large.omitted > 0, "Redact URLs and credentials before truncating at a UTF-8 boundary")
        store.buildReport = nil
        let next = try await request(.deviceRun(.status), project: a.id)
        try require(next.run?.build == nil, "A new run clears previous errors")
        print("PASS: live failure report, compiler locations, copy text, deployment errors and report limits")
        let disabled = try await request(.deviceRun(.reviewUpload), project: a.id, revision: next.run?.revision)
        try require(disabled.error != nil && store.uploads.isEmpty, "Device control alone cannot upload")
        host.allowUploads(true, for: a.id)
        let enabled = try await request(.deviceRun(.status), project: a.id)
        guard let revision = enabled.run?.revision, let access = host.runAccess[a.id] else {
            throw RunnerError.message("Missing run access")
        }
        // The earlier run selected a physical device. Use the current project and revision together.
        let currentProject = store.sortedProjects.first { $0.id == a.id }!
        let oldPlan = try await store.prepareUpload(currentProject)
        let oldReview = access.review(oldPlan, expected: revision, project: currentProject, store: store,
                                      now: Date(timeIntervalSince1970: 0))
        try require(oldReview.upload?.id == oldPlan.preview.id, "Issue a valid preview before testing expiry")
        let expired = try await request(.deviceRun(.upload(oldPlan.preview.id)), project: a.id, revision: revision)
        try require(expired.error?.contains("expired") == true && store.uploads.isEmpty, "Expired approval cannot upload")
        let uploadReview = try await request(.deviceRun(.reviewUpload), project: a.id, revision: revision)
        guard let preview = uploadReview.upload else { throw RunnerError.message(uploadReview.error ?? "Missing upload review") }
        try require(preview.bundleID == "com.example.demo" && preview.configuration == "Release" &&
                    store.uploads.isEmpty, "Review only returns public app metadata")
        host.allowUploads(false, for: a.id)
        let refusedUpload = try await request(.deviceRun(.upload(preview.id)), project: a.id, revision: revision)
        try require(refusedUpload.error != nil && store.uploads.isEmpty, "Revoking upload permission invalidates the review")
        host.allowUploads(true, for: a.id)
        let latest = try await request(.deviceRun(.status), project: a.id)
        let approved = try await request(.deviceRun(.reviewUpload), project: a.id, revision: latest.run?.revision)
        guard let token = approved.upload?.id else { throw RunnerError.message("No upload token") }
        let accepted = try await request(.deviceRun(.upload(token)), project: a.id, revision: latest.run?.revision)
        let duplicate = try await request(.deviceRun(.upload(token)), project: a.id, revision: latest.run?.revision)
        try require(accepted.run?.busy == true && duplicate.error != nil && store.uploads == [a.id],
                    "A reviewed upload starts once and reports its status")
        store.operation = nil
        print("PASS: simulated TestFlight preview, expiry, access revocation and replay prevention")
        host.allowRuns(false, for: a.id)
        let denied = try await request(.deviceRun(.status), project: a.id, rescan: true)
        try require(denied.error != nil && store.deviceScans == 1, "Disabling runs prevents device discovery")
        let revoked = try await request(start, project: a.id, revision: state.revision)
        try require(revoked.error != nil && store.runs.count == 1, "Revocation stops device access")
        print("PASS: physical device isolation, discovery, run, stale stop, cancellation and revocation")
        host.writable = true
        host.share(b.id, store: store)
        let added = try await request(.deviceRun(.status), project: b.id)
        try require(added.run != nil && host.runAccess[a.id] == nil, "New shares allow runs without changing existing permissions")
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
        try require(restarted.status?.writable == false && servers.count == 2 && host.invitation == nil && host.runAccess[b.id] != nil,
                    "Resume sharing with saved pairing, device runs enabled and Git writes off")
        host.stop()
        host.start(store: store, roots: [a.id: snapshot.repository, b.id: snapshot.repository])
        try require(Set(host.runAccess.keys) == [a.id, b.id] && !host.writable, "Multi-project sharing enables runs for each project")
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
        let root = URL(fileURLWithPath: snapshot.repository)
        let trash = root.deletingLastPathComponent().appendingPathComponent("FixtureTrash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        store.testTrash = trash
        let literal = root.appendingPathComponent(":(glob)*.swift")
        let other = root.appendingPathComponent("other.swift")
        let newFile = root.appendingPathComponent("new.txt")
        try Data("staged\n".utf8).write(to: literal)
        await store.refreshCompanionProjects([project.id])
        try await toggle(refresh(writable: true))
        let indexed = try await refresh(writable: true)
        try require(DiscardReview(indexed, visible: [0]) == nil, "No discard for staged-only files")
        do {
            try await send(.discard(indices: [0]), indexed)
            throw RunnerError.message("Unexpected discard of staged changes")
        } catch CompanionGit.Failure.stale {}
        try Data("worktree\n".utf8).write(to: literal)
        try FileManager.default.removeItem(at: other)
        try Data("keep in trash".utf8).write(to: newFile)
        await store.refreshCompanionProjects([project.id])
        let mixed = try await refresh(writable: true)
        guard let allChanges = DiscardReview(mixed, visible: Array(mixed.files.indices)),
              let one = DiscardReview(mixed, visible: mixed.visibleIndices(matching: "glob")) else {
            throw RunnerError.message("Expected companion discard actions")
        }
        try require(allChanges.indices.count == 3 && allChanges.tracked.count == 2, "Offer tracked-only and all files")
        try await send(.discard(indices: one.indices), mixed)
        let content = try String(contentsOf: literal, encoding: .utf8)
        let remaining = try await refresh(writable: true)
        try require(content == "staged\n" && remaining.files.contains { $0.staged && !$0.unstaged }
                    && !FileManager.default.fileExists(atPath: other.path), "Restore only the literal path from the index")
        guard let restore = DiscardReview(remaining, visible: remaining.visibleIndices(matching: "other")),
              restore.restoring else { throw RunnerError.message("Offer to restore deleted files") }
        try await send(.discard(indices: restore.indices), remaining)
        let recovered = try String(contentsOf: other, encoding: .utf8)
        try require(recovered == "other\n" && FileManager.default.fileExists(atPath: newFile.path), "Restore only tracked files")
        let last = try await refresh(writable: true)
        try await send(.discard(indices: last.visibleIndices(matching: "new.txt")), last)
        let trashed = try String(contentsOf: trash.appendingPathComponent("new.txt"), encoding: .utf8)
        try require(trashed == "keep in trash" && !FileManager.default.fileExists(atPath: newFile.path), "Trash only untracked files")
        try await toggle(refresh(writable: true))
        let unstaged = try await refresh(writable: true)
        try await send(.discard(indices: [0]), unstaged)
        try require(store.gitSnapshots[project.id]?.changes.isEmpty == true, "Unstage then discard restores HEAD")
        print("PASS: companion discard, partial staging, filters, literal paths, deleted files and temporary Trash")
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
        try await refused(.discard(indices: [0]), .denied, write: false)
        try await refused(.discard(indices: [0]), .stale, revision: UUID())
        try await refused(.discard(indices: [0, 0]), .stale)
        try await refused(.discard(indices: [-1]), .stale)
        try await refused(.discard(indices: []), .stale)
        try await refused(.setStaged(true, indices: [0, 0]), .stale)
        try await refused(.setStaged(true, indices: [0, -1]), .stale)
        try await refused(.setStaged(true, indices: [0]), .stale, revision: UUID())
        try await refused(.stage("other.swift"), .stale, revision: UUID())
        try await refused(.stage("outside.swift"), .stale)
        try await refused(.fetch("unlisted"), .stale)
        store.busy = true
        try await refused(.discard(indices: [0]), .busy)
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
        try await refused(.discard(indices: [0]), .stale)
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
