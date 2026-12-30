import Foundation

enum RunStatus: String, Sendable {
    case ready = "Ready to run"
    case discovering = "Finding schemes"
    case discoveryFailed = "Scheme discovery failed"
    case needsScheme = "Choose a scheme"
    case needsConfiguration = "Choose a configuration"
    case findingDevices = "Finding devices"
    case needsDestination = "Choose a destination"
    case unavailable = "Device unavailable"
    case queued = "Queued"
    case preparing = "Preparing"
    case building = "Building"
    case locating = "Locating app"
    case booting = "Starting simulator"
    case installing = "Installing"
    case locked = "Waiting for unlock"
    case launching = "Launching"
    case preparingArchive = "Preparing archive"
    case archiving = "Archiving"
    case preparingUpload = "Preparing upload"
    case analyzingUpload = "Analyzing package"
    case waitingForApple = "Waiting for Apple"
    case uploading = "Uploading to TestFlight"
    case finishingUpload = "Confirming upload"
    case uploaded = "Uploaded to App Store Connect"
    case openingArchive = "Opening archive"
    case stopping = "Stopping…"
    case succeeded = "Run succeeded"
    case launched = "Launched"
    case running = "Running"
    case stoppingApp = "Stopping app…"
    case exited = "Exited"
    case disconnected = "Console disconnected"
    case archived = "Archive succeeded"
    case failed = "Failed"
    case cancelled = "Cancelled"

    var showsProgress: Bool {
        switch self {
        case .ready, .discovering, .discoveryFailed, .needsScheme, .needsConfiguration,
             .findingDevices, .needsDestination, .unavailable, .queued: return false
        default: return true
        }
    }

    var showsAppState: Bool { self == .running || self == .stoppingApp || self == .exited || self == .disconnected }
    var didLaunch: Bool { self == .succeeded || self == .launched || showsAppState }
    var isSuccess: Bool { didLaunch || self == .archived || self == .uploaded }

    // A previous console can stay alive while another build or archive is in progress.
    func displaying(_ state: AppExecutionState) -> RunStatus {
        guard didLaunch else { return self }
        switch state {
        case .running: return .running
        case .stopping: return .stoppingApp
        case .exited: return .exited
        case .unknown: return .disconnected
        case .starting, .waitingForUnlock: return self
        }
    }
}

enum RunPhase: Int, Sendable {
    case preparing, building, installing, launching, uploading
    static let runSteps: [Self] = [.preparing, .building, .installing, .launching]
    var label: String {
        switch self {
        case .preparing: return "Prepare"
        case .building: return "Build"
        case .installing: return "Install"
        case .launching: return "Launch"
        case .uploading: return "Upload"
        }
    }
}

struct BuildProgress: Sendable {
    var phase: RunPhase = .preparing
    var activity = "Reading project files"
    var activities = 0
    var warnings = 0
    var errors = 0
    var launchOnly = false
    var archiving = false
    var testFlight = false
    var uploadStepStarted: Date?
    var lastOutput = Date()
    var startedAt = Date()
    var finishedAt: Date?
    var target = ""
    var reportTarget = ""

    var phases: [RunPhase] {
        if testFlight { return [.building, .uploading] }
        return archiving ? [.building] : launchOnly ? [.launching] : RunPhase.runSteps
    }

    func elapsed(at date: Date) -> String {
        Self.duration((finishedAt ?? date).timeIntervalSince(startedAt))
    }

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func activityDescription(at date: Date = Date()) -> String {
        guard phase == .uploading, let start = uploadStepStarted else { return activity }
        let quiet = date.timeIntervalSince(lastOutput)
        let duration = Self.duration(date.timeIntervalSince(start))
        if quiet >= 45 { return "No update for \(Self.duration(quiet)) · \(activity)" }
        return "\(activity) · \(duration)"
    }

    var failureTitle: String {
        if archiving && phase != .uploading { return "Archive failed" }
        switch phase {
        case .preparing: return "Preparation failed"
        case .building: return "Build failed"
        case .installing: return "Install failed"
        case .launching: return "Launch failed"
        case .uploading: return "TestFlight upload failed"
        }
    }
}

/// xcodebuild does not expose a stable total-task count in its text stream.
/// Report actual activities and phases instead of inventing a percentage.
struct BuildOutputParser {
    private var pending = ""
    private var diagnosticIDs: Set<String> = []
    private(set) var diagnostics: [BuildDiagnostic] = []
    private(set) var progress: BuildProgress

    init(progress: BuildProgress = BuildProgress(phase: .building, activity: "Preparing build")) {
        self.progress = progress
    }

    mutating func consume(_ text: String) {
        pending += text
        let lines = pending.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        pending = String(lines.last ?? "")
        for line in lines.dropLast() { parse(String(line)) }
        // Avoid retaining an unbounded unterminated compiler diagnostic.
        if pending.count > 32_000 { pending = String(pending.suffix(16_000)) }
    }
    mutating func finish() { parse(pending); pending = "" }
    private mutating func parse(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        progress.lastOutput = Date()
        if let diagnostic = BuildDiagnostic.parse(line), diagnosticIDs.insert(diagnostic.id).inserted {
            diagnostics.append(diagnostic)
            if diagnostic.severity == .warning { progress.warnings += 1 } else { progress.errors += 1 }
        }
        let actions: [(String, String)] = [
            ("SwiftCompile ", "Compiling Swift"), ("CompileSwift ", "Compiling Swift"),
            ("SwiftEmitModule ", "Emitting Swift module"), ("CompileC ", "Compiling"),
            ("Ld ", "Linking"), ("CodeSign ", "Signing"),
            ("CompileAssetCatalog", "Compiling assets"), ("PhaseScriptExecution ", "Running build script"),
            ("ProcessInfoPlistFile ", "Processing Info.plist"), ("Copy ", "Copying"),
            ("CpResource ", "Copying resources"), ("Touch ", "Finishing product"),
            ("SwiftDriver ", "Preparing Swift compilation"), ("Resolve Package Graph", "Resolving packages"),
            ("ComputeTargetDependencyGraph", "Planning targets"), ("CreateBuildDescription", "Preparing build plan")
        ]
        guard let action = actions.first(where: { line.hasPrefix($0.0) }) else { return }
        progress.activities += 1
        let context = line.components(separatedBy: " (in target ")
        let details = context[0].dropFirst(action.0.count).trimmingCharacters(in: .whitespaces)
        let name: String
        if details.contains("/") { name = String(details.split(separator: "/").last ?? "") }
        else { name = details }
        let target = context.count > 1 ? " · " + context[1].components(separatedBy: " from project ")[0] : ""
        progress.activity = action.1 + (name.isEmpty ? "" : " · " + String(name.prefix(140))) + target
    }
}
