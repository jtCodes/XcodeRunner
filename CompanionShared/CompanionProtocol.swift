import Foundation

struct CompanionRequest: Codable, Sendable {
    enum Action: Codable, Sendable, Equatable {
        case pair, projects, status, history, patch(String)
        case deviceRun(RunAction)
        case diff(String, Scope)
        case stage(String), unstage(String), commit(String, String)
        case setStaged(Bool, indices: [Int])
        case discard(indices: [Int])
        case fetch(String), pull(String), push(String)
        case switchBranch(String, Policy), restore(String)
    }
    enum RunAction: Codable, Sendable, Equatable {
        case status, start(UUID), launchAgain(UUID), stop
        case reviewUpload, upload(UUID)
    }
    enum Policy: String, Codable, Sendable { case clean, carry, stash }
    enum Scope: String, CaseIterable, Codable, Sendable { case all = "All", staged = "Staged", unstaged = "Unstaged" }
    let action: Action
    var project: UUID?
    var revision: UUID?
    var rescan: Bool?
    var knownSnapshot: UUID?
    var knownWritable: Bool?
}

struct CompanionReply: Codable, Sendable {
    struct Upload: Codable, Sendable, Identifiable {
        let id: UUID
        let scheme: String
        let configuration: String
        let bundleID: String
        let version: String
        let build: String
    }
    var upload: Upload?
    var run: Run?
    var pairingCode: String?
    var projects: [Project]?
    var status: Status?
    var history: [Commit]?
    var patch: String?
    var error: String?
    var snapshotID: UUID?
    var unchanged: Bool?

    struct Run: Codable, Sendable {
        struct Device: Identifiable, Codable, Sendable {
            let id: UUID
            let name: String
            let detail: String
            let available: Bool
            let canRun: Bool
            let canLaunch: Bool
        }
        let revision: UUID
        let scheme: String
        let configuration: String
        let devices: [Device]
        let selected: UUID?
        let status: String
        let busy: Bool
        let stopLabel: String?
        let warnings: Int
        let errors: Int
        let message: String?
        var build: CompanionBuildReport?
        var uploadsEnabled: Bool?

        func target(_ choice: UUID?) -> Device? {
            // If an explicitly chosen device disappears, never substitute a different one.
            devices.first { $0.id == (choice ?? selected) }
        }
    }

    struct Project: Codable, Identifiable, Sendable {
        let id: UUID
        let name: String
        let branch: String
        let count: Int
    }

    struct Status: Codable, Sendable {
        let project: Project
        let revision: UUID
        let writable: Bool
        let detached: Bool
        let files: [File]
        let branches: [String]
        let remote: String?
        let upstream: String?
        let pushTarget: String?
        let ahead: Int
        let behind: Int
        let stash: String?

        // Indices refer to the full file list in this revision, never the filtered order.
        func visibleIndices(matching filter: String) -> [Int] {
            files.indices.filter { filter.isEmpty || files[$0].displayPath.localizedCaseInsensitiveContains(filter) }
        }

        func selectionAction(for visible: [Int]) -> CompanionRequest.Action? {
            guard writable else { return nil }
            let selectable = visible.filter { !files[$0].conflict }
            guard !selectable.isEmpty else { return nil }
            let unchecked = selectable.filter { !files[$0].staged }
            // A partially staged file is already selected. Preserve its unstaged hunks.
            return unchecked.isEmpty ? .setStaged(false, indices: selectable) : .setStaged(true, indices: unchecked)
        }
    }

    struct File: Codable, Identifiable, Sendable {
        let path: String
        let displayPath: String
        let kind: String
        let staged: Bool
        let unstaged: Bool
        let conflict: Bool
        let additions: Int?
        let deletions: Int?
        // Older Macs don't advertise support for discarding this file.
        var discardable: Bool?
        var id: String { path }
    }

    struct Commit: Codable, Identifiable, Sendable {
        let id: String
        let subject: String
        let author: String
        let date: Date
    }
}
