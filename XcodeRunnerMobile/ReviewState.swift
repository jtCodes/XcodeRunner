import Foundation
import Observation

/// Freeze the reviewed revision and full-list indices while the confirmation is open.
struct DiscardReview {
    let status: CompanionReply.Status
    let indices: [Int]
    let tracked: [Int]

    init?(_ status: CompanionReply.Status, visible: [Int]) {
        let eligible = visible.filter { status.files[$0].discardable == true && status.files[$0].unstaged }
        guard status.writable, !eligible.isEmpty else { return nil }
        self.status = status
        indices = eligible
        tracked = eligible.filter { status.files[$0].kind != "Untracked" }
    }

    var restoring: Bool { indices.allSatisfy { status.files[$0].kind == "Deleted" } }
    var title: String {
        let subject = indices.count == 1 ? "“\(status.files[indices[0]].path)”" : "\(indices.count) files"
        if restoring { return "Restore \(subject)?" }
        if tracked.isEmpty { return "Move \(subject) to Trash?" }
        return "Discard changes in \(subject)?"
    }
    var message: String {
        let untracked = indices.count - tracked.count
        var lines = ["\(status.project.name) · \(status.project.branch)"]
        if restoring { lines.append("Restore deleted files from the Git index on your Mac.") }
        else if !tracked.isEmpty { lines.append("Unstaged edits will be lost on your Mac. Staged changes will be kept.") }
        if untracked > 0 {
            lines.append(untracked == 1 ? "1 untracked file will move to your Mac’s Trash."
                         : "\(untracked) untracked files will move to your Mac’s Trash.")
        }
        return lines.joined(separator: "\n\n")
    }
    var actionTitle: String {
        if restoring { return indices.count == 1 ? "Restore File" : "Restore Files" }
        if tracked.isEmpty { return "Move to Trash" }
        return indices.count == 1 ? "Discard Changes" : "Discard All \(indices.count) Files"
    }
}

/// Only read requests enter the foreground refresh loop. Writes are always explicit.
enum ReviewTarget: Equatable {
    case projects
    case repository(UUID, history: Bool)
    case file(UUID, String, CompanionRequest.Scope)
    case commit(UUID, String)

    func request(rescan: Bool, knownSnapshot: UUID?) -> CompanionRequest {
        let action: CompanionRequest.Action
        let project: UUID?
        switch self {
        case .projects: action = .projects; project = nil
        case .repository(let id, let history): action = history ? .history : .status; project = id
        case .file(let id, let path, let scope): action = .diff(path, scope); project = id
        case .commit(let id, let hash): action = .patch(hash); project = id
        }
        return CompanionRequest(action: action, project: project, rescan: rescan, knownSnapshot: knownSnapshot)
    }
}

@MainActor @Observable
final class ReviewState {
    private(set) var reply: CompanionReply?
    private(set) var lines: [Substring]?
    private(set) var checking = true
    private(set) var error: String?
    private var target: ReviewTarget?
    private var pending: UUID?

    func invalidate() {
        pending = nil
        checking = true
    }

    func update(_ next: ReviewTarget, visit: Bool, load: (CompanionRequest) async throws -> CompanionReply) async {
        guard !Task.isCancelled, visit || pending == nil else { return }
        let token = UUID()
        pending = token
        let rescan = visit || error != nil || target != next
        if visit { checking = true }
        defer {
            if token == pending {
                pending = nil
                checking = Task.isCancelled
            }
        }
        do {
            var request = next.request(rescan: rescan, knownSnapshot: rescan ? nil : reply?.snapshotID)
            request.knownWritable = reply?.status?.writable
            let result = try await load(request)
            guard !Task.isCancelled, token == pending else { return }
            if let message = result.error { error = message; return }
            if result.unchanged != true {
                if result.patch != reply?.patch {
                    lines = result.patch?.split(separator: "\n", omittingEmptySubsequences: false)
                }
                reply = result
                target = next
            }
            error = nil
        } catch {
            guard !Task.isCancelled, token == pending else { return }
            self.error = "Couldn’t refresh from your Mac. Check Wi-Fi and make sure sharing is still on."
        }
    }
}
