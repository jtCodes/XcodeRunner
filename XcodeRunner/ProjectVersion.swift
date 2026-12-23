import Foundation

struct ProjectVersion: Sendable {
    let target: String
    let configuration: String
    let version: String
    let build: String
    let file: URL
    let original: Data
    // Each key can have a different owner, even across configurations of one target.
    struct SettingSource: Sendable {
        let key: String
        let configurationID: String
        let value: String
        let projectLevel: Bool
        let selected: Bool
    }

    let sources: [SettingSource]
    var editable: Bool { unavailableReason == nil }
    var syncsConfigurations: Bool { sources.contains { !$0.selected } }
    var plistFile: URL? = nil
    var plistOriginal: Data? = nil
    var plistKeys: Set<String> = []
    var unavailableReason: String? = nil
    var targetConfigurationIDs: [String] = []

    static func load(_ project: TrackedProject) async throws -> Self {
        let settings = try await XcodeTools.appBuildSettings(for: project)
        guard let target = settings["TARGET_NAME"] as? String,
              let path = settings["PROJECT_FILE_PATH"] as? String else {
            throw RunnerError.message("Could not locate the app target's project.")
        }
        return try read(settings: settings, target: target, path: path, configuration: project.configuration)
    }

    static func read(settings: [String: Any], target: String, path: String, configuration: String) throws -> Self {
        let file = URL(fileURLWithPath: path).appendingPathComponent("project.pbxproj")
        let original = try Data(contentsOf: file)
        let plist = try PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any]
        let objects = plist?["objects"] as? [String: [String: Any]] ?? [:]
        let targets = objects.values.filter { $0["isa"] as? String == "PBXNativeTarget" && $0["name"] as? String == target }
        guard targets.count == 1, let list = targets.first?["buildConfigurationList"] as? String,
              let ids = objects[list]?["buildConfigurations"] as? [String] else {
            throw RunnerError.message("Could not locate the app target's version settings.")
        }
        let matches = ids.filter { objects[$0]?["name"] as? String == configuration }
        guard matches.count == 1, let id = matches.first else {
            throw RunnerError.message("Could not locate the selected configuration.")
        }
        let projectList = (plist?["rootObject"] as? String).flatMap { objects[$0]?["buildConfigurationList"] as? String }
        let projectIDs = projectList.flatMap { objects[$0]?["buildConfigurations"] as? [String] } ?? []

        func source(for key: String, targetID: String) -> SettingSource? {
            guard let name = objects[targetID]?["name"] as? String,
                  let local = objects[targetID]?["buildSettings"] as? [String: Any],
                  !local.keys.contains(where: { $0.hasPrefix(key + "[") }) else { return nil }
            let ownerID: String
            if local[key] == nil || ["$(inherited)", "${inherited}"].contains(local[key] as? String ?? "") {
                let matching = projectIDs.filter { objects[$0]?["name"] as? String == name }
                guard matching.count == 1, let projectID = matching.first else { return nil }
                ownerID = projectID
            } else {
                ownerID = targetID
            }
            guard let owner = objects[ownerID]?["buildSettings"] as? [String: Any],
                  !owner.keys.contains(where: { $0.hasPrefix(key + "[") }),
                  let literal = owner[key] as? String, valid(literal) else { return nil }
            return SettingSource(key: key, configurationID: ownerID, value: literal,
                                 projectLevel: ownerID != targetID, selected: targetID == id)
        }

        var info: [String: Any] = [:]
        var infoFile: URL?
        var infoData: Data?
        var reason: String?
        let generated = settings["GENERATE_INFOPLIST_FILE"] as? String == "YES"
        if let plistPath = settings["INFOPLIST_FILE"] as? String, !plistPath.isEmpty {
            var resolved = plistPath
            for (key, value) in settings {
                guard let value = value as? String else { continue }
                resolved = resolved.replacingOccurrences(of: "$(\(key))", with: value)
                    .replacingOccurrences(of: "${\(key)}", with: value)
            }
            if !resolved.hasPrefix("/"), let root = settings["PROJECT_DIR"] as? String {
                resolved = URL(fileURLWithPath: root).appendingPathComponent(resolved).path
            }
            let url = URL(fileURLWithPath: resolved)
            if !resolved.contains("$("), !resolved.contains("${"), let data = try? Data(contentsOf: url),
               let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                info = dictionary; infoFile = url; infoData = data
            } else { reason = "The app's Info.plist could not be read. Check its path in Xcode." }
        }
        var sources: [SettingSource] = []
        var infoKeys: Set<String> = []
        func field(_ setting: String, _ key: String) -> String {
            let override = "INFOPLIST_KEY_" + key
            if let value = settings[override] as? String {
                reason = "This app overrides \(key) through \(override). Edit that setting in Xcode."
                return value
            }
            if let literal = info[key] as? String,
               literal != "$(\(setting))", literal != "${\(setting)}" {
                guard valid(literal) else {
                    reason = "\(key) uses an unsupported expression or nonnumeric version. Edit it in Xcode."
                    return literal
                }
                infoKeys.insert(key)
                return literal
            }
            let value = settings[setting] as? String ?? ""
            guard info[key] != nil || generated else {
                reason = reason ?? "Info.plist does not reference \(setting). Check \(key) in Xcode."
                return value
            }
            for targetID in ids {
                guard let location = source(for: setting, targetID: targetID) else {
                    let name = objects[targetID]?["name"] as? String ?? "this configuration"
                    reason = reason ?? "Could not locate a numeric \(setting) on the target or project for \(name). Check its source in Xcode."
                    return value
                }
                guard !location.selected || location.value == value else {
                    reason = reason ?? "Xcode resolves \(setting) to a different value in \(configuration). Check for overrides in Xcode."
                    return value
                }
                sources.append(location)
            }
            return value
        }
        let version = field("MARKETING_VERSION", "CFBundleShortVersionString")
        let build = field("CURRENT_PROJECT_VERSION", "CFBundleVersion")
        return Self(target: target, configuration: configuration, version: version, build: build,
                    file: file, original: original, sources: sources, plistFile: infoFile, plistOriginal: infoData,
                    plistKeys: infoKeys, unavailableReason: reason, targetConfigurationIDs: ids)
    }

    static func valid(_ value: String) -> Bool {
        value.range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){0,2}$"#, options: .regularExpression) != nil
    }

    static func bumped(_ value: String, component: Int? = nil) -> String? {
        guard valid(value) else { return nil }
        var parts = value.split(separator: ".").compactMap { Int($0) }
        if let component {
            while parts.count < 3 { parts.append(0) }
            parts[component] += 1
            for index in parts.indices where index > component { parts[index] = 0 }
        } else { parts[parts.count - 1] += 1 }
        let result = parts.map(String.init).joined(separator: ".")
        return valid(result) ? result : nil
    }

    func editedSource(version: String, build: String, allConfigurations: Bool = false) throws -> Data {
        if let unavailableReason { throw RunnerError.message(unavailableReason) }
        guard Self.valid(version), Self.valid(build) else {
            throw RunnerError.message("Use numeric versions with up to three components, such as 1.2.3 and 42.")
        }
        let edits = sources.filter { allConfigurations || $0.selected }
        guard !edits.isEmpty else { return original }
        guard var source = String(data: original, encoding: .utf8) else {
            throw RunnerError.message("The project file is not UTF-8.")
        }
        let values = ["MARKETING_VERSION": version, "CURRENT_PROJECT_VERSION": build]
        for (id, settings) in Dictionary(grouping: edits, by: \.configurationID) {
            let pattern = #"(?ms)^([ \t]*)"# + NSRegularExpression.escapedPattern(for: id)
                + #"(?: /\*[^\n]*\*/)?[ \t]*=[ \t]*\{.*?^\1\};"#
            let matches = try NSRegularExpression(pattern: pattern).matches(in: source, range: NSRange(source.startIndex..., in: source))
            guard matches.count == 1, let match = matches.first, let objectRange = Range(match.range, in: source) else {
                throw RunnerError.message("This project format cannot be safely edited. Change the version in Xcode.")
            }
            var object = String(source[objectRange])
            for setting in settings {
                guard let value = values[setting.key], value != setting.value else { continue }
                let pattern = #"(?m)^[ \t]*"# + setting.key + #"[ \t]*=[ \t]*"?([0-9.]+)"?[ \t]*;"#
                let matches = try NSRegularExpression(pattern: pattern).matches(in: object, range: NSRange(object.startIndex..., in: object))
                guard matches.count == 1, let match = matches.first,
                      let number = Range(match.range(at: 1), in: object), object[number] == setting.value else {
                    throw RunnerError.message("Could not safely locate \(setting.key). No changes were saved.")
                }
                object.replaceSubrange(number, with: value)
            }
            source.replaceSubrange(objectRange, with: object)
        }
        let data = Data(source.utf8)
        let updated = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let objects = updated?["objects"] as? [String: [String: Any]]
        for edit in edits {
            let settings = objects?[edit.configurationID]?["buildSettings"] as? [String: Any]
            guard settings?[edit.key] as? String == values[edit.key] else {
                throw RunnerError.message("Could not verify \(edit.key). No changes were saved.")
            }
        }
        return data
    }

    func editedPlist(version: String, build: String) throws -> Data? {
        guard let original = plistOriginal, !plistKeys.isEmpty else { return nil }
        guard Self.valid(version), Self.valid(build) else { throw RunnerError.message("Enter numeric version and build values.") }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var info = try PropertyListSerialization.propertyList(from: original, format: &format) as? [String: Any] else {
            throw RunnerError.message("Could not read version plist.")
        }
        let values = [("CFBundleShortVersionString", version), ("CFBundleVersion", build)]
        if format == .xml, var source = String(data: original, encoding: .utf8) {
            for (key, value) in values where plistKeys.contains(key) {
                let regex = try NSRegularExpression(pattern: "(<key>" + key + "</key>\\s*<string>)[0-9.]+(</string>)")
                guard regex.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)) == 1,
                      let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                      let whole = Range(match.range, in: source), let prefix = Range(match.range(at: 1), in: source),
                      let suffix = Range(match.range(at: 2), in: source) else {
                    throw RunnerError.message("Unsupported Info.plist formatting. Edit the version in Xcode.")
                }
                source.replaceSubrange(whole, with: String(source[prefix]) + value + String(source[suffix]))
            }
            let result = Data(source.utf8)
            _ = try PropertyListSerialization.propertyList(from: result, format: nil)
            return result
        }
        for (key, value) in values where plistKeys.contains(key) { info[key] = value }
        return try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
    }

    var saveDescription: String {
        var notes: [String] = []
        if syncsConfigurations { notes.append("Saves across all configurations of this app.") }
        let shared = Set(sources.filter(\.projectLevel).map(\.key))
        if !shared.isEmpty {
            let fields = shared.count == 2 ? "version and build number" :
                shared.contains("MARKETING_VERSION") ? "version" : "build number"
            notes.append("Changing the project-level \(fields) affects every target that inherits it.")
        }
        if !plistKeys.isEmpty { notes.append("Info.plist may be shared by other configurations or targets.") }
        return notes.joined(separator: " ")
    }

    func syncForArchive() throws {
        // A prior bump may only have updated the Run configuration. Carry that
        // explicit version choice into the app target's Archive configuration.
        guard editable else { return }
        try save(version: version, build: build)
    }

    func save(version: String, build: String) throws {
        let data = try editedSource(version: version, build: build, allConfigurations: true)
        let infoData = try editedPlist(version: version, build: build)
        guard try Data(contentsOf: file) == original else {
            throw RunnerError.message("The project changed while editing. Close and reopen the version editor before saving.")
        }
        if let plistFile, let plistOriginal {
            guard try Data(contentsOf: plistFile) == plistOriginal else {
                throw RunnerError.message("Info.plist changed while editing. Close and reopen the version editor before saving.")
            }
        }
        // Write only files that changed. Roll the project back if the second write fails.
        if data != original { try data.write(to: file, options: .atomic) }
        do {
            if let infoData, let plistFile, infoData != plistOriginal { try infoData.write(to: plistFile, options: .atomic) }
        } catch {
            if data != original, (try? Data(contentsOf: file)) == data { try original.write(to: file, options: .atomic) }
            throw error
        }
    }
}
