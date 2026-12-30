import Foundation

@MainActor
protocol CompanionRunStore: CompanionStore {
    var destinations: [RunDestination] { get }
    func refreshCompanionDevices() async
    func companionRunInfo(_ project: TrackedProject) -> CompanionRunInfo
    func companionBuildReport(for project: TrackedProject) -> CompanionBuildReport?
    func startCompanionRun(_ project: TrackedProject, launchOnly: Bool)
    func canArchive(_ project: TrackedProject) -> Bool
    func prepareUpload(_ project: TrackedProject) async throws -> TestFlightPlan
    func startUpload(_ plan: TestFlightPlan) -> Bool
    func stop(_ project: TrackedProject)
}

struct CompanionRunInfo {
    let operation: UUID?
    let status: RunStatus
    let busy: Bool
    let stopLabel: String?
    let canRun: Bool
    let canLaunch: Bool
    var warnings = 0
    var errors = 0
    var message: String?
}

/// Scoped to one shared project. Only opaque, temporary device IDs leave the Mac.
@MainActor
final class CompanionRuns {
    private struct Context: Equatable {
        let settings: String
        let operation: UUID?
        let stopLabel: String?
    }

    private var handles: [String: UUID] = [:]
    private var context: Context?
    private var revision = UUID()
    private(set) var uploadsEnabled = false
    private var pendingUpload: (plan: TestFlightPlan, git: UUID?, expires: Date)?

    func allowUploads(_ enabled: Bool) {
        uploadsEnabled = enabled
        revision = UUID()
        pendingUpload = nil
    }

    func review(_ plan: TestFlightPlan, expected: UUID?, project: TrackedProject,
                store: any CompanionRunStore, now: Date = Date()) -> CompanionReply {
        let state = snapshot(project, store: store)
        guard uploadsEnabled, expected == state.revision, store.canArchive(project), plan.settings.valid else {
            return CompanionReply(error: "Upload settings or access changed. Check the Mac and try again.")
        }
        pendingUpload = (plan, store.gitRevisions[project.id], now.addingTimeInterval(120))
        return CompanionReply(upload: plan.preview, run: state)
    }

    func reply(_ action: CompanionRequest.RunAction, expected: UUID?, project: TrackedProject,
               store: any CompanionRunStore) -> CompanionReply {
        let state = snapshot(project, store: store)
        if action == .status { return CompanionReply(run: state) }
        guard expected == state.revision else {
            return CompanionReply(error: "The run changed on your Mac. Check its status and try again.")
        }
        switch action {
        case .status, .reviewUpload: break
        case .upload(let token):
            guard uploadsEnabled, let pending = pendingUpload, pending.plan.preview.id == token,
                  pending.expires > Date(), pending.git == store.gitRevisions[project.id],
                  store.canArchive(project), pending.plan.projectID == project.id,
                  pending.plan.settings == (project.testFlight ?? TestFlightSettings()) else {
                return CompanionReply(error: "The upload review expired or the project changed. Review it again.")
            }
            pendingUpload = nil
            guard store.startUpload(pending.plan) else {
                return CompanionReply(error: "Unable to start the upload. Check TestFlight settings on the Mac.")
            }
        case .start(let handle), .launchAgain(let handle):
            let launchOnly = action == .launchAgain(handle)
            guard let device = state.devices.first(where: { $0.id == handle }), device.available,
                  launchOnly ? device.canLaunch : device.canRun,
                  let destination = store.destinations.first(where: {
                      $0.kind == .device && $0.available && handles[$0.id] == handle
                  }) else {
                return CompanionReply(error: "This device or run is no longer available. Refresh and try again.")
            }
            var target = project
            target.destinationID = destination.id
            store.startCompanionRun(target, launchOnly: launchOnly)
        case .stop:
            guard state.stopLabel != nil else { return CompanionReply(error: "This run can no longer be stopped.") }
            store.stop(project)
        }
        // A command is bound to one observed run and must never be replayed.
        revision = UUID()
        guard let current = store.sortedProjects.first(where: { $0.id == project.id }) else {
            return CompanionReply(error: "This project is no longer shared.")
        }
        return CompanionReply(run: snapshot(current, store: store))
    }

    private func snapshot(_ project: TrackedProject, store: any CompanionRunStore) -> CompanionReply.Run {
        let info = store.companionRunInfo(project)
        let physical = store.destinations.filter { $0.kind == .device }
        let identifiers = Set(physical.map(\.id))
        handles = handles.filter { identifiers.contains($0.key) }
        let devices = physical.map { destination -> CompanionReply.Run.Device in
            let handle = handles[destination.id] ?? UUID()
            handles[destination.id] = handle
            var target = project
            target.destinationID = destination.id
            let options = store.companionRunInfo(target)
            return .init(id: handle, name: destination.name, detail: destination.detail,
                         available: destination.available, canRun: destination.available && options.canRun,
                         canLaunch: destination.available && options.canLaunch)
        }
        let selected = handles[project.destinationID]
        let stop = selected == nil ? nil : info.stopLabel
        let next = Context(settings: project.settingsKey, operation: info.operation, stopLabel: stop)
        if context != next { context = next; revision = UUID() }
        return .init(revision: revision, scheme: project.scheme, configuration: project.configuration,
                     devices: devices, selected: selected, status: info.status.rawValue, busy: info.busy,
                     stopLabel: stop, warnings: info.warnings, errors: info.errors, message: info.message,
                     build: store.companionBuildReport(for: project), uploadsEnabled: uploadsEnabled)
    }
}

extension CompanionBuildReport {
    // Send structured errors only. Build commands, environment dumps and the app console stay on the Mac.
    init(project: TrackedProject, status: RunStatus, progress: BuildProgress, diagnostics: [BuildDiagnostic]) {
        let root = URL(fileURLWithPath: project.rootPath).path + "/"
        let normalizedRoot = URL(fileURLWithPath: project.rootPath).standardizedFileURL.path + "/"
        var issues: [Issue] = []
        var remaining = 12_000
        for diagnostic in diagnostics where diagnostic.severity == .error {
            guard issues.count < 20, remaining > 0 else { break }
            let location = diagnostic.sourceURL(root: project.rootPath).map { url in
                // Standardizing a non-existent source file can resolve /private differently from its root.
                let path: String
                if let file = diagnostic.file, file.hasPrefix(root), !file.contains("/../") {
                    path = String(file.dropFirst(root.count))
                } else if url.path.hasPrefix(normalizedRoot) {
                    path = String(url.path.dropFirst(normalizedRoot.count))
                } else {
                    path = url.lastPathComponent
                }
                return String(path.suffix(300)) + (diagnostic.line.map { ":\($0)" } ?? "")
                    + (diagnostic.column.map { ":\($0)" } ?? "")
            }
            remaining -= location?.utf8.count ?? 0
            guard remaining >= 16 else { break }
            let message = Self.summary(diagnostic.message, root: root, limit: min(remaining, 1600))
            issues.append(Issue(location: location, message: message))
            remaining -= message.utf8.count
        }
        let failed = status == .failed
        let target = progress.reportTarget.hasPrefix(project.name + " · ")
            ? progress.reportTarget : [project.name, progress.reportTarget].filter { !$0.isEmpty }.joined(separator: " · ")
        let activity = progress.finishedAt == nil && !failed
            ? Self.summary(progress.activityDescription(), root: root, limit: 180) : nil
        self.init(title: failed ? progress.failureTitle : status.rawValue, target: target, failed: failed,
                  activity: activity, issues: issues, omitted: max(0, progress.errors - issues.count),
                  warnings: progress.warnings)
    }

    private static func summary(_ raw: String, root: String, limit: Int) -> String {
        // A failed command may contain a tail of unstructured output. Keep only diagnostic lines.
        let lines = raw.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
        let useful = lines.dropFirst().filter {
            $0.range(of: #"(?i)^(error\b|failed\b|unable\b|could not\b|failure reason\b|recovery suggestion\b|domain:|code:|underlying error\b|undefined symbols\b|ld:|fatal:|command \w+ failed\b)"#,
                     options: .regularExpression) != nil
        }
        let text = ([lines.first ?? "Unknown error"] + useful.prefix(6)).joined(separator: "\n")
            .replacingOccurrences(of: root, with: "")
            .replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
            .replacingOccurrences(of: #"/Users/[^/\s]+/"#, with: "~/", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)https?://[^\s]+"#, with: "[URL]", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b[\w-]*(?:token|password|secret|api[_-]?key|authorization)\s*[:=]\s*[^\n]*"#,
                                  with: "[redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(?:[a-f0-9]{8}-[a-f0-9]{16}|[a-f0-9]{40}|[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})\b"#,
                                  with: "[identifier]", options: .regularExpression)
        guard text.utf8.count > limit else { return text }
        var end = text.utf8.index(text.startIndex, offsetBy: limit - "…".utf8.count)
        while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
        return String(text.unicodeScalars[..<end]) + "…"
    }
}
