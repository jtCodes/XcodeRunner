import Foundation

/// Only accept file and branch choices the Mac can resolve from its own live checkout.
struct CompanionGit {
    let snapshot: GitChanges.Snapshot
    let revision: UUID
    let branches: GitBranches
    let allowsWrites: Bool

    enum Failure: String, LocalizedError {
        case unavailable = "This project is no longer shared. Refresh the project list."
        case stale = "The checkout changed on the Mac. Refresh and review it again."
        case denied = "This session is read-only. Enable Git changes on the Mac to edit."
        case busy = "A build or Git action is in progress on the Mac."
        case failed = "Git could not complete the action. Check XcodeRunner on your Mac for details."
        var errorDescription: String? { rawValue }
    }

    private var remote: String? {
        branches.upstream?.remote ?? (branches.remotes.contains("origin") ? "origin" : branches.remotes.first)
    }
    private var pushTarget: GitTracking? {
        guard let branch = snapshot.localBranch, let remote, snapshot.head != nil else { return nil }
        return branches.upstream ?? GitTracking(remote: remote, branch: branch)
    }

    static func project(_ project: TrackedProject, _ snapshot: GitChanges.Snapshot) -> CompanionReply.Project {
        .init(id: project.id, name: project.name, branch: snapshot.branch, count: snapshot.changes.count)
    }

    func status(_ project: TrackedProject) -> CompanionReply.Status {
        let discardable = allowsWrites ? snapshot.discardablePaths : []
        let files = snapshot.changes.map {
            CompanionReply.File(path: $0.path, displayPath: $0.displayPath, kind: $0.kind, staged: $0.staged,
                                unstaged: $0.unstaged, conflict: $0.conflicted,
                                additions: $0.lineStats?.additions, deletions: $0.lineStats?.deletions,
                                discardable: discardable.contains($0.path))
        }
        return .init(project: Self.project(project, snapshot), revision: revision, writable: allowsWrites,
                     detached: snapshot.localBranch == nil, files: files, branches: branches.local, remote: remote,
                     upstream: branches.upstream?.label, pushTarget: pushTarget?.label, ahead: branches.ahead,
                     behind: branches.behind, stash: branches.stashes.first)
    }

    func write(_ request: CompanionRequest, current: GitChanges.Snapshot) throws -> GitAction {
        guard allowsWrites else { throw Failure.denied }
        guard request.revision == revision, current.repository == snapshot.repository,
              current.gitDirectory == snapshot.gitDirectory, current.branch == snapshot.branch,
              current.head == snapshot.head, current.indexDigest == snapshot.indexDigest,
              current.fingerprint == snapshot.fingerprint, current.changes == snapshot.changes else { throw Failure.stale }

        switch request.action {
        case .discard(let indices):
            let allowed = current.discardablePaths
            guard !indices.isEmpty, Set(indices).count == indices.count else { throw Failure.stale }
            return .discard(try indices.map { index in
                guard current.changes.indices.contains(index), allowed.contains(current.changes[index].path)
                else { throw Failure.stale }
                return current.changes[index]
            })
        case .setStaged(let stage, let indices):
            guard !indices.isEmpty, Set(indices).count == indices.count else { throw Failure.stale }
            let files = try indices.map { index -> FileChange in
                guard current.changes.indices.contains(index) else { throw Failure.stale }
                let file = current.changes[index]
                guard !file.conflicted, file.staged != stage else { throw Failure.stale }
                return file
            }
            return stage ? .stage(files) : .unstage(files)
        case .stage(let path), .unstage(let path):
            guard let file = current.changes.first(where: { $0.path == path }), !file.conflicted else { throw Failure.stale }
            if case .stage = request.action { return .stage([file]) }
            return .unstage([file])
        case .commit(let summary, let details):
            return .commit(summary, details)
        case .fetch(let name):
            guard name == remote else { throw Failure.stale }
            return .fetch(name)
        case .pull(let label):
            guard let target = branches.upstream, target.label == label else { throw Failure.stale }
            return .pull(target)
        case .push(let label):
            guard let target = pushTarget, target.label == label else { throw Failure.stale }
            return .push(target, publish: branches.upstream == nil)
        case .switchBranch(let name, let policy):
            guard branches.local.contains(name), name != snapshot.localBranch else { throw Failure.stale }
            return .switchTo(name, policy == .clean ? .requireClean : policy == .stash ? .stash : .carry)
        case .restore(let revision):
            guard branches.stashes.first == revision else { throw Failure.stale }
            return .restore(revision)
        default: throw Failure.denied
        }
    }
}

@MainActor
protocol CompanionStore: AnyObject {
    var sortedProjects: [TrackedProject] { get }
    var gitSnapshots: [UUID: GitChanges.Snapshot] { get }
    var gitRevisions: [UUID: UUID] { get }
    func refreshCompanionProjects(_ ids: Set<UUID>) async
    func canEditGit(_ id: UUID) -> Bool
    func performGit(_ action: GitAction, for id: UUID, snapshot: GitChanges.Snapshot) async -> Bool
}

extension CompanionStore {
    func companionReply(_ request: CompanionRequest, roots: [UUID: String], writable: Bool,
                        active: () -> Bool) async throws -> CompanionReply {
        typealias Failure = CompanionGit.Failure
        guard active(), request.action != .pair else { throw Failure.unavailable }
        if request.rescan == true {
            switch request.action {
            case .projects:
                await refreshCompanionProjects(Set(roots.keys))
            case .status, .history, .diff, .patch:
                guard let id = request.project, roots[id] != nil else { throw Failure.unavailable }
                await refreshCompanionProjects([id])
            default: break
            }
            guard active() else { throw Failure.unavailable }
        }
        if case .projects = request.action {
            let shared = sortedProjects.compactMap { project -> CompanionReply.Project? in
                guard let snapshot = gitSnapshots[project.id], roots[project.id] == snapshot.repository else { return nil }
                return CompanionGit.project(project, snapshot)
            }
            return CompanionReply(projects: shared)
        }
        guard let id = request.project, let project = sortedProjects.first(where: { $0.id == id }),
              let snapshot = gitSnapshots[id], roots[id] == snapshot.repository else { throw Failure.unavailable }
        let repo = GitRepository(snapshot: snapshot)
        let revision = gitRevisions[id] ?? snapshot.id
        switch request.action {
        case .status, .history:
            if request.knownSnapshot == snapshot.id, request.knownWritable == writable {
                return CompanionReply(snapshotID: snapshot.id, unchanged: true)
            }
            let git = CompanionGit(snapshot: snapshot, revision: revision, branches: try await repo.branches(), allowsWrites: writable)
            var reply = CompanionReply(status: git.status(project), snapshotID: snapshot.id)
            if case .history = request.action {
                let commits = try await repo.history(limit: 60)
                reply.history = commits.map { .init(id: $0.id, subject: $0.subject, author: $0.author, date: $0.date) }
            }
            return reply
        case .patch(let hash):
            guard let commit = try await repo.history(limit: 60).first(where: { $0.id == hash }) else { throw Failure.stale }
            let document = try await repo.patch(for: commit)
            return CompanionReply(patch: document.message ?? document.rawText)
        case .diff(let path, let scope):
            guard let file = snapshot.changes.first(where: { $0.path == path }) else { throw Failure.stale }
            if request.knownSnapshot == snapshot.id {
                return CompanionReply(snapshotID: snapshot.id, unchanged: true)
            }
            let parent = URL(fileURLWithPath: snapshot.repository).appendingPathComponent(path).deletingLastPathComponent()
            let base = URL(fileURLWithPath: snapshot.repository).resolvingSymlinksInPath().path
            guard (parent.resolvingSymlinksInPath().path + "/").hasPrefix(base + "/") else { throw Failure.unavailable }
            let document = try await GitDiff.load(root: snapshot.repository, change: file,
                                                   scope: scope == .all ? .all : scope == .staged ? .staged : .unstaged)
            return CompanionReply(patch: document.message ?? document.rawText, snapshotID: snapshot.id)
        default:
            guard writable else { throw Failure.denied }
            guard canEditGit(id) else { throw Failure.busy }
            let git = CompanionGit(snapshot: snapshot, revision: revision, branches: try await repo.branches(), allowsWrites: writable)
            let fresh = try await GitChanges.read(root: project.rootPath)
            let action = try git.write(request, current: fresh)
            guard active(), gitSnapshots[id]?.repository == snapshot.repository else { throw Failure.unavailable }
            guard await performGit(action, for: id, snapshot: fresh) else { throw Failure.failed }
            return CompanionReply()
        }
    }
}
