import Foundation

/// Archive uses the scheme's Archive action/configuration, independent of the run device.
struct ArchivePlan: Sendable {
    let path: URL
    let arguments: [String]

    init(existing: URL) {
        path = existing
        arguments = []
    }

    init(project: TrackedProject, archives: URL, date: Date = Date(), identifier: UUID = UUID()) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let folder = archives.appendingPathComponent(formatter.string(from: date), isDirectory: true)
        formatter.dateFormat = "HH-mm-ss"
        let name = project.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        path = folder.appendingPathComponent("\(name) \(formatter.string(from: date)) \(identifier.uuidString).xcarchive", isDirectory: true)
        arguments = project.containerArguments + ["-scheme", project.scheme, "-destination", "generic/platform=iOS",
            "-archivePath", path.path, "archive"]
    }

    func validate(expectedVersion: String? = nil, expectedBuild: String? = nil,
                  bundleID: String? = nil, team: String? = nil) throws {
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: path.appendingPathComponent("Info.plist")), format: nil) as? [String: Any]
        guard let properties = info?["ApplicationProperties"] as? [String: Any],
              let application = properties["ApplicationPath"] as? String,
              application.hasSuffix(".app"),
              FileManager.default.fileExists(atPath: path.appendingPathComponent("Products").appendingPathComponent(application).path) else {
            throw RunnerError.message("The scheme produced a generic archive instead of a distributable app archive. Check its Archive action and Skip Install settings in Xcode. Archive: \(path.path)")
        }
        if let expectedVersion, let expectedBuild {
            let appInfo = path.appendingPathComponent("Products").appendingPathComponent(application).appendingPathComponent("Info.plist")
            let product = try PropertyListSerialization.propertyList(from: Data(contentsOf: appInfo), format: nil) as? [String: Any]
            if let bundleID, product?["CFBundleIdentifier"] as? String != bundleID {
                throw RunnerError.message("The archive’s bundle ID differs from the reviewed app. Upload stopped.")
            }
            if let team, properties["Team"] as? String != team {
                throw RunnerError.message("The archive’s signing team differs from the reviewed team. Upload stopped.")
            }
            let actualVersion = product?["CFBundleShortVersionString"] as? String ?? "unknown"
            let actualBuild = product?["CFBundleVersion"] as? String ?? "unknown"
            guard actualVersion == expectedVersion, actualBuild == expectedBuild else {
                throw RunnerError.message("Archive version mismatch: expected \(expectedVersion) (\(expectedBuild)), but built \(actualVersion) (\(actualBuild)). Open Edit Version and Save & Sync, then archive again. Archive saved at \(path.path)")
            }
        }
    }
}

/// Mac-only preferences. The private key stays in its original file.
struct TestFlightSettings: Codable, Equatable, Sendable {
    var configuration = "Release"
    var keyPath = ""
    var keyID = ""
    var issuerID = ""

    var usesKey: Bool { !keyPath.isEmpty }
    var valid: Bool {
        !usesKey || (keyPath.hasPrefix("/") && keyPath.hasSuffix(".p8") &&
            keyID.range(of: #"^[A-Za-z0-9]{10}$"#, options: .regularExpression) != nil &&
            UUID(uuidString: issuerID) != nil && FileManager.default.isReadableFile(atPath: keyPath))
    }
    var provisioning: [String] {
        var flags = ["-allowProvisioningUpdates"]
        if usesKey {
            flags += ["-authenticationKeyPath", keyPath, "-authenticationKeyID", keyID,
                      "-authenticationKeyIssuerID", issuerID]
        }
        return flags
    }
}

struct TestFlightPlan: Sendable {
    let projectID: UUID
    let settings: TestFlightSettings
    let team: String
    let preview: CompanionReply.Upload
    var savedArchive: URL? = nil

    func matchingArchive(for project: TrackedProject) -> URL? {
        guard project.id == projectID, let path = project.lastArchivePath else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension == "xcarchive",
              let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["SchemeName"] as? String == preview.scheme,
              (try? validate(ArchivePlan(existing: url))) != nil else { return nil }
        return url
    }

    static func prepare(_ project: TrackedProject, settings: TestFlightSettings) async throws -> Self {
        try await review(project, settings: settings).plan
    }

    static func review(_ project: TrackedProject, settings: TestFlightSettings) async throws
        -> (plan: Self, version: ProjectVersion) {
        var release = project
        release.configuration = settings.configuration
        let values = try await XcodeTools.appBuildSettings(for: release, genericDevice: true)
        guard let bundle = values["PRODUCT_BUNDLE_IDENTIFIER"] as? String, !bundle.isEmpty,
              let team = values["DEVELOPMENT_TEAM"] as? String, !team.isEmpty,
              let target = values["TARGET_NAME"] as? String, let path = values["PROJECT_FILE_PATH"] as? String,
              values["PLATFORM_NAME"] as? String == "iphoneos",
              values["CONFIGURATION"] as? String == settings.configuration else {
            throw RunnerError.message("Choose an iOS app scheme with a bundle identifier and signing team for this configuration.")
        }
        let version = try ProjectVersion.read(settings: values, target: target, path: path, configuration: settings.configuration)
        guard ProjectVersion.valid(version.version), ProjectVersion.valid(version.build) else {
            throw RunnerError.message("Check the app’s version and build number for this configuration.")
        }
        let preview = CompanionReply.Upload(id: UUID(), scheme: project.scheme, configuration: settings.configuration,
                                            bundleID: bundle, version: version.version, build: version.build)
        return (Self(projectID: project.id, settings: settings, team: team, preview: preview), version)
    }

    func archiveArguments(_ plan: ArchivePlan) -> [String] {
        plan.arguments.dropLast() + ["-configuration", settings.configuration] +
            settings.provisioning + ["CODE_SIGN_STYLE=Automatic", "archive"]
    }

    func uploadArguments(_ plan: ArchivePlan, directory: URL) throws -> [String] {
        let options: [String: Any] = [
            "destination": "upload", "method": "app-store-connect", "teamID": team,
            "signingStyle": "automatic", "manageAppVersionAndBuildNumber": true, "uploadSymbols": true
        ]
        let file = directory.appendingPathComponent("ExportOptions.plist")
        try PropertyListSerialization.data(fromPropertyList: options, format: .xml, options: 0)
            .write(to: file, options: .atomic)
        return ["-exportArchive", "-archivePath", plan.path.path, "-exportOptionsPlist", file.path,
                "-exportPath", directory.appendingPathComponent("Export").path] + settings.provisioning
    }

    func validate(_ plan: ArchivePlan) throws {
        try plan.validate(expectedVersion: preview.version, expectedBuild: preview.build,
                          bundleID: preview.bundleID, team: team)
    }
}
