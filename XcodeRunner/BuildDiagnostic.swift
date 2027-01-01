import Foundation

enum DiagnosticSeverity: String, Sendable { case warning, error }
enum DiagnosticFilter: String, CaseIterable { case all = "All", errors = "Errors", warnings = "Warnings" }

enum OutputDestination {
    case build, console, issues(DiagnosticFilter)
}

struct OutputNavigationRequest {
    let id = UUID()
    let projectID: UUID
    let destination: OutputDestination
}

struct BuildDiagnostic: Identifiable, Equatable, Sendable {
    let severity: DiagnosticSeverity
    let message: String
    var file: String?
    var line: Int?
    var column: Int?
    var id: String { "\(severity.rawValue)|\(file ?? "")|\(line ?? 0)|\(column ?? 0)|\(message)" }
    var locationLabel: String? {
        guard let file else { return nil }
        return URL(fileURLWithPath: file).lastPathComponent + (line.map { ":\($0)" } ?? "") + (column.map { ":\($0)" } ?? "")
    }
    func sourceURL(root: String) -> URL? {
        guard let file else { return nil }
        if file.hasPrefix("file://"), let url = URL(string: file), url.isFileURL { return url.standardizedFileURL }
        let path = (file as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return URL(fileURLWithPath: root).appendingPathComponent(path).standardizedFileURL
    }
    private static let located = try! NSRegularExpression(pattern: #"^(.+?):([0-9]+)(?::([0-9]+))?:\s*(warning|error|fatal error):\s*(.+)$"#)
    private static let fileOnly = try! NSRegularExpression(pattern: #"^(.+\.(?:xcodeproj|xcworkspace|swift|m|mm|c|h|plist|entitlements)):\s*(warning|error|fatal error):\s*(.+)$"#)
    private static let general = try! NSRegularExpression(pattern: #"^(?:(?:xcodebuild|swiftc?|clang|ld|codesign):\s*)?(warning|error|fatal error):\s*(.+)$"#)
    private static let ansi = try! NSRegularExpression(pattern: "\u{001B}\\[[0-?]*[ -/]*[@-~]")
    static func parse(_ raw: String) -> Self? {
        let clean = ansi.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
        let text = clean as NSString
        let range = NSRange(location: 0, length: text.length)
        if let match = located.firstMatch(in: clean, range: range) {
            return Self(severity: text.substring(with: match.range(at: 4)) == "warning" ? .warning : .error,
                message: text.substring(with: match.range(at: 5)), file: text.substring(with: match.range(at: 1)),
                line: Int(text.substring(with: match.range(at: 2))),
                column: match.range(at: 3).location == NSNotFound ? nil : Int(text.substring(with: match.range(at: 3))))
        }
        if let match = fileOnly.firstMatch(in: clean, range: range) {
            return Self(severity: text.substring(with: match.range(at: 2)) == "warning" ? .warning : .error,
                message: text.substring(with: match.range(at: 3)), file: text.substring(with: match.range(at: 1)))
        }
        if let match = general.firstMatch(in: clean, range: range) {
            return Self(severity: text.substring(with: match.range(at: 1)) == "warning" ? .warning : .error,
                message: text.substring(with: match.range(at: 2)))
        }
        return nil
    }
}

// Only offer setup advice for recognizable tool failures. Keep the original
// diagnostic and source location intact for Issues and companion reports.
enum SetupIssue: Equatable {
    case localBinary(String)
    case xcode, license, components, platform, pods, packages, team, signing, developerMode

    static func identify(_ output: String) -> Self? {
        let text = output.lowercased()
        if text.contains("full xcode is required") || text.contains("is a command line tools instance")
            || text.contains("invalid active developer path") || text.contains("invalid developer directory") { return .xcode }
        if text.contains("xcode license") || text.contains("xcode and apple sdks license") { return .license }
        if text.contains("xcodebuild -runfirstlaunch") || text.contains("required system content is missing") { return .components }
        if (text.contains("ios ") && text.contains("is not installed") && text.contains("platform"))
            || text.contains("unable to find a runtime matching")
            || text.contains("sdk \"iphoneos\" cannot be located")
            || text.contains("sdk \"iphonesimulator\" cannot be located") { return .platform }
        if text.contains("sandbox is not in sync with the podfile.lock")
            || (text.contains("pods/target support files/") && (text.contains("unable to open") || text.contains("no such file"))) { return .pods }
        if let match = output.firstMatch(of: #/local binary target '([^'\n]+)' at '[^'\n]+' does not contain a binary artifact/#) {
            return .localBinary(String(match.1.prefix(100)))
        }
        if text.contains("could not resolve package dependencies") || text.contains("missing package product")
            || text.contains("failed to clone repository") { return .packages }
        if text.contains("requires a development team") { return .team }
        if (text.contains("no profiles for") && text.contains("were found"))
            || text.contains("no signing certificate") || text.contains("requires a provisioning profile") { return .signing }
        if text.contains("developer mode is disabled") || text.contains("developer mode must be enabled") { return .developerMode }
        return nil
    }

    var advice: String {
        switch self {
        case .xcode: return "Install full Xcode in Applications or check the selected developer directory and DEVELOPER_DIR."
        case .license: return "Review and accept the Xcode license on this Mac, then retry."
        case .components: return "Finish Xcode’s one-time setup on this Mac to install required components."
        case .platform: return "Install the required iOS platform or Simulator runtime in Xcode Settings → Components."
        case .pods: return "Run pod install in the Podfile folder and use the .xcworkspace."
        case .localBinary(let name): return "Missing or invalid local binary for \(name). Build or restore it using the project’s setup instructions, then refresh schemes."
        case .packages: return "Check package URLs, versions, network access and private repository credentials, then retry."
        case .team: return "Select a development team in the app target’s Signing & Capabilities settings."
        case .signing: return "Check the target’s signing team, certificate and provisioning profile for this destination."
        case .developerMode: return "Enable Developer Mode in Privacy & Security on the device, then reconnect it."
        }
    }
}
