import SwiftUI
import AppKit
import Combine

@MainActor
final class RunnerStore: ObservableObject, CompanionStore {
    let companion = CompanionHost()
    @Published var projects: [TrackedProject] = []
    private static let lastProjectKey = "XcodeRunner.lastSelectedProjectID"
    @Published var selection: UUID? {
        didSet {
            if let selection, projects.contains(where: { $0.id == selection }) {
                UserDefaults.standard.set(selection.uuidString, forKey: Self.lastProjectKey)
            } else if projects.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.lastProjectKey)
            }
        }
    }
    @Published var destinations: [RunDestination] = []
    @Published private(set) var gitSnapshots: [UUID: GitChanges.Snapshot] = [:]
    @Published private(set) var gitOperation: (id: UUID, title: String)?
    @Published private(set) var gitRevisions: [UUID: UUID] = [:]
    @Published var scanErrors: [UUID: String] = [:]
    @Published private(set) var statuses: [UUID: RunStatus] = [:]
    @Published var logs: [UUID: ConsoleLog] = [:]
    @Published private(set) var runIDs: [UUID: UUID] = [:]
    @Published var consoles: [UUID: AppConsoleSession] = [:]
    @Published private(set) var appStates: [UUID: AppExecutionState] = [:]
    @Published private(set) var lastFinishedID: UUID?
    private var consoleStateObservers: [UUID: AnyCancellable] = [:]
    private var launchingConsole: AppConsoleSession?
    @Published var activeID: UUID?
    @Published var waitingForUnlockID: UUID?
    @Published var queue: [UUID] = [] {
        didSet { queueRevision = UUID() }
    }
    private var queueRevision = UUID()
    private var physicalDiscoveryFailed = false
    @Published var loadingDevices = false
    @Published private(set) var setupAdvice: [UUID: String] = [:]
    private var discoveryCommands: [UUID: CommandRunner] = [:]
    @Published private(set) var discoveryStarted: [UUID: Date] = [:]
    @Published var discovering: Set<UUID> = []
    @Published var recommendedSchemes: [UUID: String] = [:]
    @Published var message: String?
    @Published var importing = false
    @Published var pendingUpload: TrackedProject?
    @Published var pendingImport: ProjectImportReview?
    @Published var importStatus: String?
    @Published var buildProgress: [UUID: BuildProgress] = [:]
    @Published var diagnostics: [UUID: [BuildDiagnostic]] = [:]
    @Published private(set) var outputNavigation: OutputNavigationRequest?
    private var buildParser: BuildOutputParser?
    @Published var deviceMessage: String?
    private var watchers: [UUID: ProjectWatcher] = [:]
    private var watcherRoots: [UUID: [String]] = [:]
    private var foregroundObserver: AnyCancellable?
    private var scanTasks: [UUID: Task<Void, Never>] = [:]
    private var scanAgain: Set<UUID> = []
    private var command: CommandRunner?
    private var cancelRequested = false
    private let storage: URL

    init() {
        storage = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XcodeRunner/projects.json")
        if FileManager.default.fileExists(atPath: storage.path) {
            do { projects = try JSONDecoder().decode([TrackedProject].self, from: Data(contentsOf: storage)) }
            catch { message = "Could not read saved projects: \(error.localizedDescription)" }
        }
        let savedID = UserDefaults.standard.string(forKey: Self.lastProjectKey).flatMap(UUID.init(uuidString:))
        selection = projects.first(where: { $0.id == savedID })?.id ?? projects.first?.id
        if let selection { UserDefaults.standard.set(selection.uuidString, forKey: Self.lastProjectKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.lastProjectKey) }
        for project in projects {
            watch(project)
            scan(project.id)
            checkCachedSchemes(project)
        }
        foregroundObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                for project in self.projects { self.scan(project.id) }
            }
        Task { await refreshDevices() }
    }

    var selected: TrackedProject? { projects.first { $0.id == selection } }
    var sortedProjects: [TrackedProject] {
        projects.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func save() {
        do {
            try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(projects).write(to: storage, options: .atomic)
        } catch { message = "Could not save projects: \(error.localizedDescription)" }
    }
    func update(_ id: UUID, _ edit: (inout TrackedProject) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        edit(&projects[index]); save()
    }
    func addProject() {
        guard !importing else { return }
        let panel = NSOpenPanel()
        panel.title = "Add projects or a folder"
        panel.message = "Run your app once in Xcode first. Then choose its workspace, project, or a folder to scan."
        panel.canChooseFiles = true; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true; importStatus = "Finding Xcode projects…"
        Task {
            defer { if pendingImport == nil { importing = false } }
            do {
                let choices = try await Task.detached { try XcodeTools.discover(in: url) }.value
                guard !choices.isEmpty else { throw RunnerError.message("No Xcode projects or workspaces found below this folder.") }
                let folderImport = !["xcworkspace", "xcodeproj"].contains(url.pathExtension)
                let candidates = XcodeTools.containersToImport(choices,
                    saved: projects.map { URL(fileURLWithPath: $0.containerPath) }, folderImport: folderImport)
                let skipped = choices.count - candidates.count
                if choices.count > 1 && !candidates.isEmpty {
                    pendingImport = ProjectImportReview(candidates: candidates, alreadyAdded: skipped)
                    importStatus = "Choose projects to import"
                } else {
                    await importCandidates(candidates, alreadyAdded: skipped)
                }
            } catch { importStatus = "Import failed"; message = error.localizedDescription }
        }
    }
    func cancelImportReview() {
        guard pendingImport != nil else { return }
        pendingImport = nil
        importing = false
        importStatus = "Import cancelled"
    }
    func confirmImport(_ selectedPaths: Set<String>) {
        guard let review = pendingImport else { return }
        let chosen = review.candidates.filter { selectedPaths.contains($0.path) }
        guard !chosen.isEmpty else { return }
        pendingImport = nil
        Task {
            defer { importing = false }
            await importCandidates(chosen, alreadyAdded: review.alreadyAdded, excluded: review.candidates.count - chosen.count)
        }
    }
    private func importCandidates(_ candidates: [URL], alreadyAdded: Int, excluded: Int = 0) async {
        let added = candidates.map { add($0, discoverSchemes: false) }
        if let first = added.first { selection = first }
        for (index, id) in added.enumerated() {
            importStatus = "Loading schemes \(index + 1) of \(added.count)…"
            await refreshSchemes(id, reportErrors: false)
        }
        importStatus = "Imported \(added.count) project\(added.count == 1 ? "" : "s")"
            + (alreadyAdded > 0 ? " · \(alreadyAdded) already added" : "")
            + (excluded > 0 ? " · \(excluded) excluded" : "")
    }
    @discardableResult
    func add(_ url: URL, discoverSchemes: Bool = true) -> UUID {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = projects.first(where: { $0.containerPath == url.path }) { selection = existing.id; return existing.id }
        let project = TrackedProject(containerPath: url.path, rootPath: url.deletingLastPathComponent().path)
        projects.append(project); selection = project.id; save(); watch(project); scan(project.id)
        if discoverSchemes { Task { await refreshSchemes(project.id, reportErrors: false) } }
        return project.id
    }
    func removableProjectIDs(from ids: Set<UUID>) -> Set<UUID> {
        ids.intersection(projects.map(\.id)).filter { $0 != activeID && $0 != gitOperation?.id && !queue.contains($0) }
    }
    func remove(_ id: UUID) { removeProjects([id]) }
    func removeProjects(_ ids: Set<UUID>) {
        let removable = removableProjectIDs(from: ids)
        guard !removable.isEmpty else { return }
        for id in removable {
            discoveryCommands[id]?.cancel()
            setupAdvice[id] = nil
            companion.unshare(id)
            consoles[id]?.stop(); consoles[id] = nil
            consoleStateObservers[id] = nil; appStates[id] = nil
            if lastFinishedID == id { lastFinishedID = nil }
            watchers[id] = nil; watcherRoots[id] = nil; scanTasks[id]?.cancel(); scanTasks[id] = nil
            scanAgain.remove(id)
            gitSnapshots[id] = nil; gitRevisions[id] = nil; logs[id] = nil; runIDs[id] = nil; scanErrors[id] = nil
            statuses[id] = nil; buildProgress[id] = nil; diagnostics[id] = nil; recommendedSchemes[id] = nil
        }
        projects.removeAll { removable.contains($0.id) }
        if let selection, removable.contains(selection) { self.selection = projects.first?.id }
        save()
    }
    private func watch(_ project: TrackedProject, gitDirectory: String? = nil) {
        let roots = [project.rootPath] + (gitDirectory.map { [$0] } ?? [])
        guard watcherRoots[project.id] != roots else { return }
        watcherRoots[project.id] = roots
        watchers[project.id] = ProjectWatcher(roots: roots) { [weak self] in self?.scan(project.id) }
    }
    func scan(_ id: UUID, immediate: Bool = false) {
        guard let project = projects.first(where: { $0.id == id }) else { return }
        if scanTasks[id] != nil { scanAgain.insert(id); return }
        scanTasks[id] = Task {
            defer {
                scanTasks[id] = nil
                if scanAgain.remove(id) != nil { scan(id) }
            }
            do {
                if !immediate { try await Task.sleep(for: .milliseconds(300)) }
                let snapshot = try await GitChanges.read(root: project.rootPath)
                guard !Task.isCancelled, projects.contains(where: { $0.id == id }) else { return }
                if gitSnapshots[id]?.changes != snapshot.changes || gitSnapshots[id]?.fingerprint != snapshot.fingerprint
                    || gitSnapshots[id]?.branch != snapshot.branch || gitSnapshots[id]?.head != snapshot.head {
                    gitRevisions[id] = UUID()
                }
                gitSnapshots[id] = snapshot
                scanErrors[id] = nil
                watch(project, gitDirectory: snapshot.gitDirectory)
            } catch {
                guard !Task.isCancelled else { return }
                gitSnapshots[id] = nil
                scanErrors[id] = error.localizedDescription
            }
        }
    }
    func refreshCompanionProjects(_ ids: Set<UUID>) async {
        // A scan already in progress may have read Git before the phone returned.
        for id in ids { await scanTasks[id]?.value }
        for id in ids { scan(id, immediate: true) }
        for id in ids { await scanTasks[id]?.value }
    }

    func canEditGit(_ id: UUID) -> Bool {
        guard gitOperation == nil, let snapshot = gitSnapshots[id],
              !queue.contains(where: { $0 == id || gitSnapshots[$0]?.repository == snapshot.repository })
        else { return false }
        guard let activeID else { return true }
        guard let running = gitSnapshots[activeID] else { return false }
        return activeID != id && running.repository != snapshot.repository
    }

    func performGit(_ action: GitAction, for id: UUID, snapshot: GitChanges.Snapshot) async -> Bool {
        guard canEditGit(id) else { return false }
        gitOperation = (id, action.title)
        defer { gitOperation = nil; next() }
        var succeeded = false
        do {
            try await GitRepository(snapshot: snapshot).perform(action)
            succeeded = true
        } catch {
            // Remotes can include credentials. Never display embedded URL credentials.
            message = error.localizedDescription.replacingOccurrences(
                of: #"(?i)(https?://)[^/\s]+@"#, with: "$1", options: .regularExpression)
        }
        // Drain any scan started by filesystem events before enabling another write.
        let related = Set(gitSnapshots.filter { $0.value.repository == snapshot.repository }.keys).union([id])
        for projectID in related {
            await scanTasks[projectID]?.value
            scan(projectID, immediate: true)
        }
        for projectID in related { await scanTasks[projectID]?.value }
        return succeeded
    }

    // Cached lists from earlier releases may still allow the desktop app on an iOS destination.
    private func checkCachedSchemes(_ project: TrackedProject) {
        guard !project.schemes.isEmpty else { return }
        discovering.insert(project.id)
        Task {
            defer { discovering.remove(project.id) }
            let options = await Task.detached(priority: .utility) {
                SchemeRecommendation.mobileOptions(schemes: project.schemes, project: project)
            }.value
            guard let index = projects.firstIndex(where: { $0.id == project.id }),
                  projects[index].schemes == project.schemes else { return }
            recommendedSchemes[project.id] = options.recommended
            if options.schemes != project.schemes {
                projects[index].schemes = options.schemes
                if !options.schemes.contains(project.scheme) { projects[index].scheme = "" }
            }
        }
    }

    func refreshSchemes(_ id: UUID, reportErrors: Bool = true) async {
        guard let project = projects.first(where: { $0.id == id }), !discovering.contains(id) else { return }
        let runner = CommandRunner()
        discoveryCommands[id] = runner
        discoveryStarted[id] = Date()
        discovering.insert(id)
        defer {
            discoveryCommands[id] = nil
            discoveryStarted[id] = nil
            discovering.remove(id)
        }
        do {
            let result = try await XcodeTools.schemes(for: project, runner: runner)
            guard projects.contains(where: { $0.id == id }) else { return }
            recommendedSchemes[id] = result.recommended
            if statuses[id] == .discoveryFailed { statuses[id] = nil; setupAdvice[id] = nil }
            update(id) {
                $0.schemes = result.schemes; $0.configurations = result.configurations
                if !result.schemes.contains($0.scheme) { $0.scheme = result.recommended ?? "" }
                if !result.configurations.contains($0.configuration) { $0.configuration = result.configurations.first ?? "Debug" }
            }
        } catch is CancellationError {
            guard projects.contains(where: { $0.id == id }) else { return }
            append("Scheme discovery cancelled. Choose Refresh Schemes to retry.\n", to: id)
        } catch {
            guard projects.contains(where: { $0.id == id }) else { return }
            statuses[id] = .discoveryFailed
            let detail = error.localizedDescription
            let lines = detail.components(separatedBy: .newlines)
            let summary = lines.first { $0.localizedCaseInsensitiveContains("error:") }
                ?? lines.first { !$0.isEmpty && !$0.contains("exited with status") }
            setupAdvice[id] = SetupIssue.identify(detail)?.advice ?? summary.map { String($0.prefix(240)) }
            append(detail + "\n", to: id)
            if reportErrors { showOutput(id, .build) }
        }
    }
    func refreshDevices() async {
        guard !loadingDevices else { return }
        loadingDevices = true; deviceMessage = nil
        defer { loadingDevices = false }
        var found: [RunDestination] = []
        var errors: [String] = []
        // Independent discovery failures do not hide the other destination type.
        async let physical = XcodeTools.devices()
        async let simulated = XcodeTools.simulators()
        do { found += try await physical; physicalDiscoveryFailed = false }
        catch { physicalDiscoveryFailed = true; errors.append("iPhone discovery: \(error.localizedDescription)") }
        do { found += try await simulated } catch { errors.append("Simulator discovery: \(error.localizedDescription)") }
        destinations = RunDestination.ordered(found)
        if !errors.isEmpty {
            let detail = errors.joined(separator: "\n")
            deviceMessage = (SetupIssue.identify(detail).map { $0.advice + "\n" } ?? "") + detail
        }
    }
    private func readiness(_ project: TrackedProject) -> RunStatus {
        if discovering.contains(project.id) { return .discovering }
        if project.scheme.isEmpty || !project.schemes.contains(project.scheme) { return .needsScheme }
        if !project.configurations.contains(project.configuration) { return .needsConfiguration }
        if project.destinationID.isEmpty { return .needsDestination }
        if !destinations.contains(where: { $0.id == project.destinationID && $0.available }) {
            return loadingDevices ? .findingDevices : .unavailable
        }
        return .ready
    }
    func status(for project: TrackedProject) -> RunStatus {
        if discoveryCommands[project.id] != nil { return .discovering }
        if queue.contains(project.id) { return .queued }
        guard let result = statuses[project.id] else { return readiness(project) }
        guard let state = appState(for: project) else { return result }
        return result.displaying(state)
    }
    func appState(for project: TrackedProject) -> AppExecutionState? {
        if waitingForUnlockID == project.id { return .waitingForUnlock }
        guard consoles[project.id]?.runSettingsKey == project.settingsKey else { return nil }
        return appStates[project.id]
    }
    func canRun(_ project: TrackedProject) -> Bool {
        gitOperation == nil && activeID != project.id && !queue.contains(project.id) && appState(for: project) != .stopping
            && readiness(project) == .ready
    }
    func canArchive(_ project: TrackedProject) -> Bool {
        gitOperation == nil && activeID == nil && queue.isEmpty && !discovering.contains(project.id)
            && !project.scheme.isEmpty && project.schemes.contains(project.scheme)
    }
    func archive(_ project: TrackedProject) {
        guard canArchive(project) else { return }
        start(project, launchOnly: false, archiving: true)
    }
    func prepareUpload(_ project: TrackedProject) async throws -> TestFlightPlan {
        try await TestFlightPlan.prepare(project, settings: project.testFlight ?? TestFlightSettings())
    }
    func startUpload(_ plan: TestFlightPlan) -> Bool {
        guard let project = projects.first(where: { $0.id == plan.projectID }),
              canArchive(project), project.scheme == plan.preview.scheme,
              (project.testFlight ?? TestFlightSettings()) == plan.settings, plan.settings.valid else { return false }
        start(project, launchOnly: false, archiving: true, upload: plan)
        return true
    }
    func openLastArchive(_ project: TrackedProject) {
        guard let path = project.lastArchivePath else { return }
        Task {
            do {
                try await XcodeArchiveOpener.open(URL(fileURLWithPath: path))
                append("Archive sent to Xcode: \(path)\n", to: project.id)
            } catch {
                append("Could not open archive in Xcode: \(error.localizedDescription)\n\(path)\n", to: project.id)
                message = "Could not open archive in Xcode: \(error.localizedDescription)\n\(path)"
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
    }
    func canLaunch(_ project: TrackedProject) -> Bool {
        guard let destination = destinations.first(where: { $0.id == project.destinationID }),
              project.usesDeviceStats(on: destination) == (project.lastRunDeviceStats == true) else { return false }
        return canRun(project) && project.lastBundleID != nil && project.lastRunSettings == project.settingsKey
            && project.lastRunGitState != nil && gitSnapshots[project.id]?.fingerprint == project.lastRunGitState && scanErrors[project.id] == nil
    }
    var canRunSelectedProject: Bool { selected.map(canRun) ?? false }
    func runSelectedProject() {
        guard let project = selected, canRun(project) else { return }
        enqueue(project.id)
    }
    func enqueue(_ id: UUID) {
        guard let project = projects.first(where: { $0.id == id }), canRun(project) else { return }
        queue.append(id); next()
    }
    func unqueue(_ id: UUID) { queue.removeAll { $0 == id } }
    private func next() {
        guard gitOperation == nil, activeID == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let project = projects.first(where: { $0.id == id }) else { next(); return }
        start(project, launchOnly: false)
    }
    func launchAgain(_ project: TrackedProject) {
        guard activeID == nil, canLaunch(project) else { return }
        start(project, launchOnly: true)
    }
    enum StopAction: String {
        case discovery = "Stop Scheme Discovery"
        case cancel = "Stop Current Operation"
        case unqueue = "Remove from Queue"
        case terminate = "Stop App"
    }

    func stopAction(for project: TrackedProject) -> StopAction? {
        if activeID == project.id { return cancelRequested ? nil : .cancel }
        if discoveryCommands[project.id] != nil { return .discovery }
        if queue.contains(project.id) { return .unqueue }
        return appState(for: project) == .running ? .terminate : nil
    }

    func stop(_ project: TrackedProject) {
        switch stopAction(for: project) {
        case .discovery: discoveryCommands[project.id]?.cancel()
        case .cancel: cancelActiveOperation()
        case .unqueue: unqueue(project.id)
        case .terminate:
            do { try consoles[project.id]?.requestAppTermination() }
            catch { message = "Could not stop the app. \(error.localizedDescription)" }
        case nil: break
        }
    }

    func shutdown() {
        for runner in discoveryCommands.values { runner.cancel() }
        companion.stop()
        queue.removeAll()
        cancelActiveOperation()
        for console in consoles.values { console.stop() }
    }
    private func cancelActiveOperation() {
        guard let activeID else { return }
        cancelRequested = true
        statuses[activeID] = .stopping
        command?.cancel()
        launchingConsole?.stop()
    }
    private func append(_ text: String, to id: UUID) {
        logs[id, default: ConsoleLog()].append(text)
    }
    private func start(_ project: TrackedProject, launchOnly: Bool, archiving: Bool = false, upload: TestFlightPlan? = nil) {
        activeID = project.id; cancelRequested = false
        runIDs[project.id] = UUID()
        let device = destinations.first { $0.id == project.destinationID }
        let target = upload.map { "\(project.scheme) · \($0.settings.configuration) · TestFlight" } ?? (archiving ? "\(project.scheme) · Archive" :
            [project.scheme, project.configuration, device?.label].compactMap { $0 }.joined(separator: " · "))
        let reportTarget = archiving ? target :
            [project.scheme, project.configuration, device?.kind == .simulator ? "iOS Simulator" : "iOS device"]
                .joined(separator: " · ")
        statuses[project.id] = archiving ? .preparingArchive : launchOnly ? .launching : .preparing
        buildProgress[project.id] = BuildProgress(
            phase: archiving ? .building : launchOnly ? .launching : .preparing,
            activity: upload != nil ? "Preparing TestFlight archive" : archiving ? "Reading archive version" : launchOnly ? "Preparing launch" : "Reading Git changes",
            launchOnly: launchOnly, archiving: archiving, testFlight: upload != nil, target: target, reportTarget: reportTarget)
        setupAdvice[project.id] = nil
        diagnostics[project.id] = []
        logs[project.id] = ConsoleLog()
        append("\(project.name) · \(project.scheme) · \(upload?.settings.configuration ?? project.configuration)\n\(Date().formatted())\n\n", to: project.id)
        let runner = CommandRunner(); command = runner
        Task {
            defer {
                buildProgress[project.id]?.finishedAt = Date()
                activeID = nil; command = nil; buildParser = nil; launchingConsole = nil; waitingForUnlockID = nil
                next()
            }
            do {
                if archiving {
                    try await performArchive(project, runner: runner, upload: upload)
                    return
                }
                guard let destination = destinations.first(where: { $0.id == project.destinationID && $0.available }) else {
                    throw RunnerError.message("Selected device is unavailable. Refresh destinations and reconnect it.")
                }
                let deviceStats = project.usesDeviceStats(on: destination)
                var bundleID = project.lastBundleID ?? ""
                var runGitState: String?
                if !launchOnly {
                    runGitState = (try? await GitChanges.read(root: project.rootPath))?.fingerprint
                    try checkCancellation()
                    let derived = storage.deletingLastPathComponent().appendingPathComponent("DerivedData/\(project.id.uuidString)")
                    var arguments = project.containerArguments + ["-scheme", project.scheme, "-configuration", project.configuration,
                        "-destination", destination.kind == .device ? "generic/platform=iOS" : "platform=iOS Simulator,id=\(destination.id)",
                        "-derivedDataPath", derived.path]
                    statuses[project.id] = .building
                    setPhase(.building, activity: "Preparing build", id: project.id)
                    if deviceStats {
                        append("Device Stats enabled for this Debug build.\n", to: project.id)
                        arguments += try await DeviceStatsBuild.arguments(in: derived, runner: runner)
                        try checkCancellation()
                    }
                    buildParser = buildProgress[project.id].map { BuildOutputParser(progress: $0) }
                    _ = try await execute(runner, "/usr/bin/xcodebuild", arguments + ["build"], project: project, timeout: 3600, trackBuild: true)
                    try checkCancellation()
                    statuses[project.id] = .locating
                    buildProgress[project.id]?.activity = "Locating the built application"
                    let settings = try await runner.run("/usr/bin/xcodebuild", arguments + ["-showBuildSettings", "-json"], directory: project.rootPath, mergeStandardError: false)
                    let product = try XcodeTools.appProduct(settingsText: settings)
                    bundleID = product.bundleID
                    guard FileManager.default.fileExists(atPath: product.path) else { throw RunnerError.message("Built app was not found: \(product.path)") }
                    try checkCancellation()
                    if destination.kind == .simulator { try await boot(destination, runner: runner, project: project) }
                    await disconnectConsoles(projectID: project.id, destination: destination, bundleID: bundleID)
                    try checkCancellation()
                    statuses[project.id] = .installing
                    setPhase(.installing, activity: "Installing on \(destination.name)", id: project.id)
                    let install = destination.kind == .device
                        ? ["devicectl", "device", "install", "app", "--device", destination.id, "--timeout", "120", product.path]
                        : ["simctl", "install", destination.id, product.path]
                    _ = try await withUnlockedDevice(destination, project: project, runner: runner, phase: .installing, status: .installing) {
                        try await self.execute(runner, "/usr/bin/xcrun", install, project: project, timeout: 150)
                    }
                } else if destination.kind == .simulator { try await boot(destination, runner: runner, project: project) }
                try checkCancellation()
                statuses[project.id] = .launching
                setPhase(.launching, activity: "Opening on \(destination.name)", id: project.id)
                await disconnectConsoles(projectID: project.id, destination: destination, bundleID: bundleID)
                try checkCancellation()
                try await withUnlockedDevice(destination, project: project, runner: runner, phase: .launching, status: .launching) {
                    let console = AppConsoleSession(destination: destination, bundleID: bundleID,
                                                    runSettingsKey: project.settingsKey, deviceStats: deviceStats)
                    self.consoles[project.id] = console
                    self.observeConsoleState(console, projectID: project.id)
                    self.launchingConsole = console
                    console.start(directory: project.rootPath)
                    do { try await console.waitForLaunch() }
                    catch {
                        await console.stopAndWait()
                        self.launchingConsole = nil
                        throw error
                    }
                    self.launchingConsole = nil
                }
                try checkCancellation()
                if !launchOnly {
                    update(project.id) {
                        $0.baseline = nil; $0.lastRunGitState = runGitState; $0.lastSuccess = Date(); $0.lastBundleID = bundleID
                        $0.lastDestinationID = destination.id; $0.lastRunSettings = project.settingsKey
                        $0.lastRunDeviceStats = deviceStats
                    }
                }
                statuses[project.id] = launchOnly ? .launched : .succeeded
                lastFinishedID = project.id
                append("\n✓ \(launchOnly ? "Launch" : "Build, install, and launch") succeeded.\n", to: project.id)
                scan(project.id)
            } catch {
                launchingConsole?.stop()
                let cancelled = cancelRequested || error is CancellationError
                statuses[project.id] = cancelled ? .cancelled : .failed
                if !cancelled { recordRunFailure(error, projectID: project.id) }
                lastFinishedID = project.id
                append("\n\(cancelled ? "Cancelled. Changes remain pending." : error.localizedDescription)\n", to: project.id)
            }
        }
    }
    private func performArchive(_ project: TrackedProject, runner: CommandRunner, upload: TestFlightPlan?) async throws {
        let archives = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/Archives", isDirectory: true)
        if let upload, let saved = upload.savedArchive {
            guard saved.path == project.lastArchivePath else {
                throw RunnerError.message("The saved archive changed. Review the upload again.")
            }
            let existing = ArchivePlan(existing: saved)
            try upload.validate(existing)
            try checkCancellation()
            append("Reusing the saved archive without rebuilding.\n", to: project.id)
            try await performUpload(upload, archive: existing, project: project, runner: runner)
            return
        }
        let plan = ArchivePlan(project: project, archives: archives)
        try FileManager.default.createDirectory(at: plan.path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let expected: ProjectVersion?
        if let upload {
            expected = nil
            append("TestFlight · \(upload.preview.bundleID) · \(upload.preview.version) (\(upload.preview.build))\n", to: project.id)
        } else {
            let version = try await ProjectVersion.load(project)
            try checkCancellation()
            try version.syncForArchive()
            expected = version
            append("Archive uses the scheme’s Archive configuration. Expected \(version.version) (\(version.build)).\n", to: project.id)
        }
        try checkCancellation()
        statuses[project.id] = .archiving
        setPhase(.building, activity: "Preparing archive build", id: project.id)
        buildParser = buildProgress[project.id].map { BuildOutputParser(progress: $0) }
        let arguments = upload?.archiveArguments(plan) ?? plan.arguments
        _ = try await execute(runner, "/usr/bin/xcodebuild", arguments, project: project, timeout: 7200, trackBuild: true)
        try checkCancellation()
        if let upload { try upload.validate(plan) }
        else if let expected { try plan.validate(expectedVersion: expected.version, expectedBuild: expected.build) }
        update(project.id) { $0.lastArchivePath = plan.path.path }
        if let upload {
            try await performUpload(upload, archive: plan, project: project, runner: runner)
            return
        }
        statuses[project.id] = .openingArchive
        setPhase(.building, activity: "Archive saved. Opening in Xcode Organizer…", id: project.id)
        defer { statuses[project.id] = .archived }
        lastFinishedID = project.id
        append("\n✓ Archive succeeded: \(plan.path.path)\nOpening in Xcode Organizer…\n", to: project.id)
        do {
            try await XcodeArchiveOpener.open(plan.path, cancelled: { self.cancelRequested })
            append("Archive sent to Xcode. If Organizer is not visible, choose Window → Organizer → Archives in Xcode.\n", to: project.id)
        } catch {
            append("Archive saved, but the Xcode handoff failed: \(error.localizedDescription)\nUse Open Last Archive in Xcode to retry.\n", to: project.id)
            message = "Archive succeeded, but the Xcode handoff failed.\n\(error.localizedDescription)\n\(plan.path.path)"
            NSWorkspace.shared.activateFileViewerSelecting([plan.path])
        }
    }
    private func performUpload(_ upload: TestFlightPlan, archive plan: ArchivePlan,
                               project: TrackedProject, runner: CommandRunner) async throws {
        statuses[project.id] = .preparingUpload
        setPhase(.uploading, activity: "Packaging and signing \(upload.preview.bundleID)", id: project.id)
        buildProgress[project.id]?.uploadStepStarted = Date()
        append("Archive saved at \(plan.path.path)\nXcode manages the uploaded build number.\n", to: project.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let export = try upload.uploadArguments(plan, directory: directory)
        try checkCancellation()
        _ = try await execute(runner, "/usr/bin/xcodebuild", export, project: project, timeout: 7200)
        statuses[project.id] = .uploaded
        lastFinishedID = project.id
        append("Upload complete. Check App Store Connect for processing and tester availability.\n", to: project.id)
    }

    private func reportUpload(_ event: TestFlightProgress.Update, id: UUID) {
        guard activeID == id, !cancelRequested, var progress = buildProgress[id], progress.phase == .uploading else { return }
        let now = Date()
        if progress.activity != event.detail {
            progress.activity = event.detail
            progress.uploadStepStarted = now
            progress.activities += 1
            statuses[id] = event.status
            append("\nTestFlight · \(event.detail)\n", to: id)
        }
        progress.lastOutput = now
        buildProgress[id] = progress
    }

    func showOutput(_ projectID: UUID, _ destination: OutputDestination) {
        outputNavigation = OutputNavigationRequest(projectID: projectID, destination: destination)
    }
    private func recordRunFailure(_ error: Error, projectID: UUID) {
        var issues = diagnostics[projectID] ?? []
        let extracted = error.localizedDescription.components(separatedBy: .newlines).compactMap(BuildDiagnostic.parse)
        for issue in extracted where !issues.contains(where: { $0.id == issue.id }) { issues.append(issue) }
        if !issues.contains(where: { $0.severity == .error }) {
            issues.append(BuildDiagnostic(severity: .error, message: String(error.localizedDescription.prefix(4000))))
        }
        diagnostics[projectID] = issues
        let errors = issues.filter { $0.severity == .error }.map(\.message)
        setupAdvice[projectID] = SetupIssue.identify((errors + [error.localizedDescription]).joined(separator: "\n"))?.advice
        // Deployment failures may arrive after the compiler stream has closed.
        buildProgress[projectID]?.errors = issues.filter { $0.severity == .error }.count
        buildProgress[projectID]?.warnings = issues.filter { $0.severity == .warning }.count
        showOutput(projectID, .issues(.errors))
    }
    private func observeConsoleState(_ console: AppConsoleSession, projectID: UUID) {
        appStates[projectID] = console.appState
        // Observe lifecycle only, never the high-frequency log text. Deliver after
        // the published fields settle and ignore callbacks from replaced sessions.
        consoleStateObservers[projectID] = Publishers.CombineLatest3(console.$status, console.$isRunning, console.$launched)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak console] _ in
                guard let self, let console, self.consoles[projectID]?.id == console.id else { return }
                if self.appStates[projectID] != console.appState { self.appStates[projectID] = console.appState }
            }
    }
    private func withUnlockedDevice<T>(_ destination: RunDestination, project: TrackedProject, runner: CommandRunner,
                                       phase: RunPhase, status: RunStatus, operation: () async throws -> T) async throws -> T {
        guard destination.kind == .device else { return try await operation() }
        defer { waitingForUnlockID = nil }
        return try await DeviceUnlockGate().perform(check: {
            try await DeviceLockState.query(destination: destination, runner: runner)
        }, checkCancellation: { try self.checkCancellation() }, waiting: { remaining in
            if self.waitingForUnlockID == nil { self.append("\nDevice locked. Waiting up to two minutes for unlock…\n", to: project.id) }
            self.waitingForUnlockID = project.id
            self.statuses[project.id] = .locked
            self.setPhase(phase, activity: "Unlock \(destination.name) to continue · \(remaining / 60):\(String(format: "%02d", remaining % 60)) remaining", id: project.id)
        }, resuming: {
            if self.waitingForUnlockID != nil { self.append("Device unlocked. Continuing \(status.rawValue.lowercased())…\n", to: project.id) }
            self.waitingForUnlockID = nil
            self.statuses[project.id] = status
            self.setPhase(phase, activity: "\(status.rawValue) on \(destination.name)", id: project.id)
        }, operation: operation)
    }
    private func disconnectConsoles(projectID: UUID, destination: RunDestination, bundleID: String) async {
        let previous = consoles.filter {
            $0.key == projectID || ($0.value.destination.id == destination.id && $0.value.bundleID == bundleID)
        }.map(\.value)
        for console in previous { await console.stopAndWait() }
    }
    private func checkCancellation() throws { if cancelRequested { throw CancellationError() } }
    private func setPhase(_ phase: RunPhase, activity: String, id: UUID) {
        buildProgress[id]?.phase = phase
        buildProgress[id]?.activity = activity
        buildProgress[id]?.lastOutput = Date()
    }
    private func execute(_ runner: CommandRunner, _ executable: String, _ arguments: [String], project: TrackedProject,
                         timeout: TimeInterval, trackBuild: Bool = false) async throws -> String {
        let display = arguments.contains("-authenticationKeyPath")
            ? (arguments.contains("-exportArchive") ? "-exportArchive (API key)" : "archive (API key)")
            : arguments.joined(separator: " ")
        append("\n› \(URL(fileURLWithPath: executable).lastPathComponent) \(display)\n", to: project.id)
        // Buffer output off the UI thread, then consume in command order. No late
        // callbacks may update the phase after the next command has started.
        let output = CommandOutputBuffer()
        let delivery = arguments.first == "-exportArchive" ? TestFlightProgress() : nil
        let pump = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let chunk = output.drain()
                receiveOutput(chunk, projectID: project.id, trackBuild: trackBuild)
                if let delivery, let event = await delivery.consume(chunk), !Task.isCancelled {
                    reportUpload(event, id: project.id)
                }
            }
        }
        defer {
            pump.cancel()
            receiveOutput(output.drain(), projectID: project.id, trackBuild: trackBuild)
            if trackBuild {
                buildParser?.finish()
                if let progress = buildParser?.progress { buildProgress[project.id] = progress }
                if let issues = buildParser?.diagnostics { diagnostics[project.id] = issues }
                buildParser = nil
            }
        }
        return try await runner.run(executable, arguments, directory: project.rootPath, timeout: timeout) { text in output.append(text) }
    }
    private func receiveOutput(_ text: String, projectID: UUID, trackBuild: Bool) {
        guard !text.isEmpty else { return }
        append(text, to: projectID)
        if trackBuild {
            buildParser?.consume(text)
            if let progress = buildParser?.progress { buildProgress[projectID] = progress }
            if let issues = buildParser?.diagnostics, diagnostics[projectID]?.count != issues.count { diagnostics[projectID] = issues }
        } else { buildProgress[projectID]?.lastOutput = Date() }
    }
    private func boot(_ destination: RunDestination, runner: CommandRunner, project: TrackedProject) async throws {
        statuses[project.id] = .booting
        setPhase(buildProgress[project.id]?.launchOnly == true ? .launching : .installing,
                 activity: "Starting \(destination.name)", id: project.id)
        let response = try await runner.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], mergeStandardError: false)
        let groups = try XcodeTools.json(response, containing: "devices")["devices"] as? [String: [[String: Any]]] ?? [:]
        let state = groups.values.flatMap { $0 }.first { $0["udid"] as? String == destination.id }?["state"] as? String
        if state != "Booted" {
            _ = try await execute(runner, "/usr/bin/xcrun", ["simctl", "boot", destination.id], project: project, timeout: 60)
        }
        _ = try await execute(runner, "/usr/bin/xcrun", ["simctl", "bootstatus", destination.id, "-b"], project: project, timeout: 180)
        let selectedDeveloper = try await CommandRunner.developerDirectory()
        let xcode = try XcodeLaunchPolicy.application(developerDirectory: selectedDeveloper)
        let candidates = ["Contents/Applications/DeviceHub.app", "Contents/Developer/Applications/Simulator.app"]
        guard let application = candidates.map({ xcode.appendingPathComponent($0) })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw RunnerError.message("The selected Xcode has no Device Hub or Simulator app: \(xcode.path)")
        }
        _ = try await runner.run("/usr/bin/open", ["-a", application.path])
    }
}

extension RunnerStore: CompanionRunStore {
    func refreshCompanionDevices() async {
        guard !loadingDevices else { return }
        loadingDevices = true
        defer { loadingDevices = false }
        let simulators = destinations.filter { $0.kind == .simulator }
        do {
            let devices = try await XcodeTools.devices()
            destinations = RunDestination.ordered(devices + simulators)
            physicalDiscoveryFailed = false
        } catch {
            destinations = simulators
            physicalDiscoveryFailed = true
        }
    }

    func companionBuildReport(for project: TrackedProject) -> CompanionBuildReport? {
        let id = project.id
        guard !queue.contains(id), let progress = buildProgress[id] else { return nil }
        return CompanionBuildReport(project: project, status: status(for: project), progress: progress,
                                    diagnostics: diagnostics[id] ?? [])
    }

    func companionRunInfo(_ project: TrackedProject) -> CompanionRunInfo {
        let id = project.id
        let queued = queue.contains(id)
        let progress = queued ? nil : buildProgress[id]
        let archiving = activeID == id && progress?.archiving == true
        let issue: String?
        if loadingDevices { issue = "Finding devices…" }
        else if physicalDiscoveryFailed { issue = "Device discovery failed. Refresh to try again." }
        else if discovering.contains(id) { issue = "Finding schemes…" }
        else if project.scheme.isEmpty || !project.schemes.contains(project.scheme) ||
                    !project.configurations.contains(project.configuration) {
            issue = "Choose a scheme and configuration on your Mac."
        } else if gitOperation != nil { issue = "Waiting for Git to finish." }
        else if archiving { issue = progress?.testFlight == true ? nil : "An archive is in progress on your Mac." }
        else if activeID != nil && activeID != id { issue = "A new run will join the queue." }
        else { issue = nil }
        return .init(operation: queued ? queueRevision : runIDs[id], status: status(for: project),
                     busy: activeID == id || queued || appState(for: project) == .stopping,
                     stopLabel: archiving || discoveryCommands[id] != nil ? nil : stopAction(for: project)?.rawValue,
                     canRun: !loadingDevices && canRun(project),
                     canLaunch: !loadingDevices && activeID == nil && canLaunch(project),
                     warnings: progress?.warnings ?? 0, errors: progress?.errors ?? 0, message: issue)
    }

    func startCompanionRun(_ project: TrackedProject, launchOnly: Bool) {
        if projects.first(where: { $0.id == project.id })?.destinationID != project.destinationID {
            update(project.id) { $0.destinationID = project.destinationID }
        }
        if launchOnly { launchAgain(project) }
        else { enqueue(project.id) }
    }
}
