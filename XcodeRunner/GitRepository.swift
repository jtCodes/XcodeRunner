import Foundation

extension FileChange {
    var conflicted: Bool { kind == "Conflict" }
    var staged: Bool { !conflicted && gitStatus != "??" && gitStatus?.first != " " && gitStatus != nil }
    var unstaged: Bool { !conflicted && gitStatus?.last != " " && gitStatus != nil }
    var indexPaths: [String] {
        if gitStatus?.first == "R", let originalPath { return [originalPath, path] }
        return [path]
    }
}

extension GitChanges.Snapshot {
    var discardablePaths: Set<String> {
        guard fingerprint != nil, !changes.contains(where: \.conflicted) else { return [] }
        let counts = changes.reduce(into: [String: Int]()) { $0[$1.path, default: 0] += 1 }
        return Set(changes.compactMap { file in
            // A staged deletion may share a path with an untracked replacement.
            guard counts[file.path] == 1, !file.path.hasSuffix("/"),
                  file.gitStatus == "??" || "MTD".contains(file.gitStatus?.last ?? " ") else { return nil }
            return file.path
        })
    }
}

struct GitTracking: Equatable, Sendable {
    let remote: String
    let branch: String
    var label: String { "\(remote)/\(branch)" }
}

struct GitBranches: Sendable {
    var local: [String] = []
    var remote: [GitTracking] = []
    var remotes: [String] = []
    var upstream: GitTracking?
    var ahead = 0
    var behind = 0
    var gone = false
    var stashes: [String] = []
}

enum BranchChanges: Sendable { case requireClean, carry, stash }

struct GitCommit: Identifiable, Sendable {
    let id: String
    let author: String
    let date: Date
    let subject: String
}

enum GitAction: Sendable {
    case stage([FileChange]), unstage([FileChange]), commit(String, String)
    case discard([FileChange])
    case create(String), switchTo(String, BranchChanges = .requireClean), track(GitTracking, BranchChanges = .requireClean)
    case restore(String)
    case fetch(String), pull(GitTracking), push(GitTracking, publish: Bool)

    var title: String {
        switch self {
        case .stage: return "Staging"
        case .unstage: return "Unstaging"
        case .discard: return "Discarding changes"
        case .commit: return "Committing"
        case .create: return "Creating branch"
        case .switchTo, .track: return "Switching branches"
        case .restore: return "Restoring changes"
        case .fetch: return "Fetching"
        case .pull: return "Pulling"
        case .push: return "Pushing"
        }
    }
}

/// All paths in status output are relative to the worktree, including for nested projects.
struct GitRepository: Sendable {
    let snapshot: GitChanges.Snapshot
    private let runner = CommandRunner()
    var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    @discardableResult
    private func git(_ args: [String], limit: Int = 16_000_000) async throws -> String {
        let output = try await runner.run("/usr/bin/git",
            ["--no-pager", "--no-optional-locks", "-C", snapshot.repository] + args,
            environment: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"], captureLimit: limit, mergeStandardError: false)
        guard output.utf8.count < limit else { throw RunnerError.message("Git output exceeded the display limit.") }
        return output
    }

    func branches() async throws -> GitBranches {
        var result = GitBranches()
        result.remotes = try await git(["remote"]).split(separator: "\n").map(String.init)
        let format = "%(refname)%00%(symref)%00%(upstream:remotename)%00%(upstream:remoteref)%00%(upstream:track,nobracket)"
        let refs = try await git(["for-each-ref", "--format=" + format, "refs/heads/", "refs/remotes/"])
        for line in refs.split(separator: "\n") {
            let parts = line.components(separatedBy: "\0")
            guard parts.count == 5, parts[1].isEmpty else { continue }
            if parts[0].hasPrefix("refs/heads/") {
                let name = String(parts[0].dropFirst("refs/heads/".count))
                result.local.append(name)
                guard name == snapshot.localBranch, result.remotes.contains(parts[2]),
                      parts[3].hasPrefix("refs/heads/") else { continue }
                result.upstream = GitTracking(remote: parts[2], branch: String(parts[3].dropFirst("refs/heads/".count)))
                result.gone = parts[4] == "gone"
                for pair in parts[4].components(separatedBy: ", ") {
                    if pair.hasPrefix("ahead ") { result.ahead = Int(pair.dropFirst(6)) ?? 0 }
                    if pair.hasPrefix("behind ") { result.behind = Int(pair.dropFirst(7)) ?? 0 }
                }
            } else if let remote = result.remotes.first(where: { parts[0].hasPrefix("refs/remotes/\($0)/") }) {
                result.remote.append(GitTracking(remote: remote, branch: String(parts[0].dropFirst("refs/remotes/\(remote)/".count))))
            }
        }
        if let branch = snapshot.localBranch {
            let entries = try await git(["stash", "list", "--format=%H%x00%gs"])
            result.stashes = entries.split(separator: "\n").compactMap { entry in
                let parts = entry.components(separatedBy: "\0")
                return parts.count == 2 && parts[1] == "On \(branch): XcodeRunner" ? parts[0] : nil
            }
        }
        return result
    }

    func history(limit: Int) async throws -> [GitCommit] {
        guard let head = snapshot.head else { return [] }
        let text = try await git(["log", "-z", "--no-show-signature", "--format=%H%x00%an%x00%at%x00%s",
                                  "--max-count=\(limit)", head, "--"])
        let fields = text.components(separatedBy: "\0")
        var commits = [GitCommit]()
        for i in stride(from: 0, to: fields.count - 3, by: 4) {
            guard let seconds = Double(fields[i + 2]) else { continue }
            commits.append(GitCommit(id: fields[i], author: fields[i+1], date: Date(timeIntervalSince1970: seconds),
                                     subject: fields[i+3]))
        }
        return commits
    }

    func patch(for commit: GitCommit) async throws -> GitDiffDocument {
        let output = try await git(["show", "--format=%B", "--no-color", "--no-ext-diff", "--no-textconv",
                                    "--no-show-signature", "--first-parent", "--patch", commit.id, "--"], limit: 2_097_152)
        return GitDiff.parse(output)
    }

    private var stale: RunnerError { .message("The repository changed. Review the refreshed changes and try again.") }

    private func validateCheckout() async throws {
        let root = try await git(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .newlines)
        let branch = try? await git(["symbolic-ref", "--quiet", "HEAD"]).trimmingCharacters(in: .newlines)
        let head = try? await git(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines)
        guard root == snapshot.repository, branch == snapshot.localBranch.map({ "refs/heads/" + $0 }),
              head == snapshot.head else { throw stale }
    }

    private func validateIndex() throws {
        guard try GitChanges.indexDigest(directory: snapshot.gitDirectory) == snapshot.indexDigest else { throw stale }
    }

    func perform(_ action: GitAction) async throws {
        try await validateCheckout()
        switch action {
        case .stage(let files), .unstage(let files):
            try validateIndex()
            guard !files.isEmpty, files.allSatisfy({ !$0.conflicted && snapshot.changes.contains($0) }) else { throw stale }
            // Limit literal path handling to explicit file operations. Stash builds its own pathspecs.
            if case .stage = action {
                let paths = files.filter(\.unstaged).map(\.path)
                guard !paths.isEmpty else { throw stale }
                try await git(["--literal-pathspecs", "add", "-A", "--"] + paths)
            } else {
                let paths = files.filter(\.staged).flatMap(\.indexPaths)
                guard !paths.isEmpty else { throw stale }
                try await git(["--literal-pathspecs", "reset", "-q", "--"] + paths)
            }
        case .discard(let files):
            try await discard(files)
        case .commit(let summary, let body):
            try requireNormalState()
            let title = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, snapshot.localBranch != nil else { throw RunnerError.message("Choose a branch and enter a commit summary.") }
            let staged = snapshot.changes.filter(\.staged)
            let paths = try await git(["diff", "--cached", "--no-renames", "--name-only", "-z", "--"])
            let indexed = Set(paths.split(separator: "\0").map { Data($0.utf8) })
            guard !staged.isEmpty, indexed == Set(staged.flatMap(\.indexPaths).map { Data($0.utf8) }) else {
                throw RunnerError.message("The index includes different files than shown. Check staged changes across the entire repository.")
            }
            let message = body.trimmingCharacters(in: .whitespacesAndNewlines)
            try validateIndex()
            try await git(["commit", "-m", title] + (message.isEmpty ? [] : ["-m", message]))
        case .create(let name):
            try requireNormalState()
            guard !name.hasPrefix("-"), name != "HEAD", snapshot.head != nil else { throw RunnerError.message("Choose a valid branch name after the first commit.") }
            try await git(["check-ref-format", "refs/heads/" + name])
            try await git(["switch", "--no-overwrite-ignore", "-c", name])
        case .switchTo(let name, let policy):
            guard !name.hasPrefix("-"), try await branches().local.contains(name) else { throw stale }
            try await switchBranch(["--no-guess", "--", name], policy: policy)
        case .track(let target, let policy):
            guard !target.branch.hasPrefix("-"), try await branches().remote.contains(target) else { throw stale }
            try await switchBranch(["-c", target.branch, "--track", "refs/remotes/" + target.label], policy: policy)
        case .restore(let revision):
            try await requireClean()
            guard try await branches().stashes.contains(revision) else { throw stale }
            try await git(["stash", "apply", "--index", revision])
        case .fetch(let remote):
            guard try await branches().remotes.contains(remote) else { throw stale }
            try await git(["fetch", "--no-recurse-submodules", "--", remote])
        case .pull(let target):
            try await requireClean()
            guard try await branches().upstream == target else { throw stale }
            try await git(["fetch", "--no-recurse-submodules", "--", target.remote, "refs/heads/" + target.branch])
            try await validateCheckout()
            try await requireClean()
            try await git(["merge", "--ff-only", "--no-autostash", "--no-overwrite-ignore", "FETCH_HEAD"])
        case .push(let target, let publish):
            try requireNormalState()
            let info = try await branches()
            guard let branch = snapshot.localBranch, snapshot.head != nil, info.remotes.contains(target.remote),
                  publish ? (info.upstream == nil && target.branch == snapshot.localBranch) : info.upstream == target
            else { throw stale }
            try await git(["push", "--no-follow-tags", "--recurse-submodules=no"] + (publish ? ["--set-upstream"] : []) +
                          ["--", target.remote, "refs/heads/" + branch + ":refs/heads/" + target.branch])
        }
    }

    private func discard(_ files: [FileChange]) async throws {
        try requireNormalState()
        let allowed = snapshot.discardablePaths
        guard !files.isEmpty, Set(files.map(\.path)).count == files.count,
              files.allSatisfy({ allowed.contains($0.path) && snapshot.changes.contains($0) }) else { throw stale }

        let tracked = files.filter { $0.gitStatus != "??" }.map(\.path)
        let current = try await GitChanges.read(root: snapshot.root)
        guard current.repository == snapshot.repository, current.gitDirectory == snapshot.gitDirectory,
              current.head == snapshot.head, current.localBranch == snapshot.localBranch,
              current.fingerprint == snapshot.fingerprint, current.changes == snapshot.changes else { throw stale }
        try validateIndex()
        try requireNormalState()

        // Only move reviewed, individual untracked files. Never recurse or fall back to permanent deletion.
        let base = URL(fileURLWithPath: snapshot.repository).resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: snapshot.root).resolvingSymlinksInPath().path + "/"
        let untracked = try files.filter { $0.gitStatus == "??" }.map { file in
            let url = base.appendingPathComponent(file.path)
            let parent = url.deletingLastPathComponent()
            var info = stat()
            guard url.path.hasPrefix(root), parent.resolvingSymlinksInPath().path == parent.path,
                  !file.path.split(separator: "/").contains(".."), lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG || (info.st_mode & S_IFMT) == S_IFLNK else { throw stale }
            return url
        }
        if !tracked.isEmpty {
            // Git defaults to the index, preserving staged edits, including staged renames.
            try await git(["--literal-pathspecs", "restore", "--worktree", "--no-recurse-submodules", "--"] + tracked)
        }
        for url in untracked { try trash(url) }
    }

    private func switchBranch(_ arguments: [String], policy: BranchChanges) async throws {
        try requireNormalState()
        let save = policy == .stash ? try await !isClean() : false
        if save {
            guard snapshot.localBranch != nil, snapshot.head != nil else {
                throw RunnerError.message("Create a branch and a first commit before stashing.")
            }
            try await git(["stash", "push", "--include-untracked", "--message", "XcodeRunner"])
        }
        do {
            if policy != .carry { try await requireClean() }
            try await git(["switch", "--no-overwrite-ignore"] + arguments)
        } catch {
            guard save else { throw error }
            throw RunnerError.message("Your changes were stashed on \(snapshot.branch). Use Restore stash on that branch to reapply them.\n\(error.localizedDescription)")
        }
    }

    private func requireNormalState() throws {
        let markers = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer"]
        guard !snapshot.changes.contains(where: \.conflicted),
              !markers.contains(where: { FileManager.default.fileExists(atPath: snapshot.gitDirectory + "/" + $0) })
        else { throw RunnerError.message("Finish the current Git operation or resolve conflicts first.") }
    }

    private func isClean() async throws -> Bool {
        try await git(["status", "--porcelain=v1", "-z", "--untracked-files=normal"]).isEmpty
    }

    private func requireClean() async throws {
        try requireNormalState()
        guard try await isClean() else {
            throw RunnerError.message("Commit or stash changes in the worktree before switching branches or pulling.")
        }
    }
}
