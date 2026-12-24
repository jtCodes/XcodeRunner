import Foundation
import Observation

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
