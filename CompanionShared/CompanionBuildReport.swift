import Foundation

struct CompanionBuildReport: Codable, Sendable, Equatable {
    struct Issue: Codable, Sendable, Equatable {
        let location: String?
        let message: String

        var text: String {
            (location.map { $0 + ": " } ?? "") + "error: " + message
        }
    }

    let title: String
    let target: String
    let failed: Bool
    let activity: String?
    let issues: [Issue]
    let omitted: Int
    let warnings: Int

    var text: String {
        var lines = [title, target]
        if let activity { lines.append(activity) }
        let errors = issues.count + omitted
        lines.append("\(errors) \(errors == 1 ? "error" : "errors"), \(warnings) \(warnings == 1 ? "warning" : "warnings")")
        if !issues.isEmpty { lines.append("") }
        lines += issues.map(\.text)
        if omitted > 0 { lines.append("… \(omitted) additional errors on the Mac.") }
        return lines.joined(separator: "\n")
    }
}
