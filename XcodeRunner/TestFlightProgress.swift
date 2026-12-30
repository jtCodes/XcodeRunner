import Foundation

/// Follow only the log bundle announced by this export. Never forward raw delivery logs.
actor TestFlightProgress {
    struct Update: Equatable, Sendable {
        let status: RunStatus
        let detail: String
    }

    private let temporary: URL
    private var delivery: URL?
    private var outputTail = ""
    private var logTail = ""
    private var offset: UInt64 = 0
    private var nextRead = Date.distantPast

    init(temporary: URL = FileManager.default.temporaryDirectory) {
        self.temporary = temporary.resolvingSymlinksInPath().standardizedFileURL
    }

    func consume(_ output: String, now: Date = Date()) -> Update? {
        var update: Update?
        if !output.isEmpty {
            let lines = Self.lines(output, tail: &outputTail)
            for line in lines {
                if delivery == nil, line.contains("IDEDistribution"), line.contains(".xcdistributionlogs") {
                    for path in line.components(separatedBy: "\"") where path.hasSuffix(".xcdistributionlogs") && path.hasPrefix("/") {
                        let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
                        guard folder.deletingLastPathComponent().path == temporary.path,
                              folder.pathExtension == "xcdistributionlogs" else { continue }
                        delivery = folder.appendingPathComponent("ContentDelivery.log")
                        break
                    }
                }
                if let event = Self.parse(line) { update = event }
            }
        }
        guard let delivery, now >= nextRead else { return update }
        nextRead = now.addingTimeInterval(1)
        do {
            guard try delivery.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  delivery.resolvingSymlinksInPath().standardizedFileURL.path == delivery.path else { return update }
            let file = try FileHandle(forReadingFrom: delivery)
            defer { try? file.close() }
            let end = try file.seekToEnd()
            if offset > end { offset = 0; logTail = "" }
            guard end > offset else { return update }
            // Delivery can log large JSON responses. Keep only the most recent progress.
            if end - offset > 262_144 { offset = end - 262_144; logTail = "" }
            try file.seek(toOffset: offset)
            let bytes = try file.read(upToCount: Int(end - offset)) ?? Data()
            offset += UInt64(bytes.count)
            for line in Self.lines(String(decoding: bytes, as: UTF8.self), tail: &logTail) where line.contains("Show Progress:") {
                if let event = Self.parse(line) { update = event }
            }
        } catch {
            // Xcode may create, rotate or remove its log during the export.
        }
        return update
    }

    private static func lines(_ chunk: String, tail: inout String) -> [String] {
        let pieces = (tail + chunk).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        tail = String(pieces.last?.suffix(4096) ?? "")
        return pieces.dropLast().map(String.init)
    }

    static func parse(_ line: String) -> Update? {
        let text = line.lowercased()
        if text.contains("waiting for app store connect analysis response") {
            return Update(status: .waitingForApple, detail: "Waiting for App Store Connect to analyze the package")
        }
        if text.contains("sending analysis to app store connect") {
            return Update(status: .analyzingUpload, detail: "Sending package metadata to Apple")
        }
        if text.contains("analyzing package") {
            return Update(status: .analyzingUpload, detail: "Analyzing the signed package")
        }
        if text.contains("preparing to upload") || text.contains("making copy of") {
            return Update(status: .preparingUpload, detail: "Preparing the signed package")
        }
        if text.contains("contacting apple services") {
            return Update(status: .preparingUpload, detail: "Contacting Apple services")
        }
        if text.contains("waiting for app store connect processing") || text.contains("waiting for upload response")
            || text.contains("package upload completed") {
            return Update(status: .finishingUpload, detail: "Waiting for upload confirmation from Apple")
        }
        if text.contains("uploading package") || text.contains("uploading app to app store connect")
            || (text.contains("uploading ") && text.contains(".ipa")) {
            return Update(status: .uploading, detail: "Transferring the app to App Store Connect")
        }
        // In particular, UPLOAD_COMPLETE can refer to the XML metadata alone.
        // Only the export command's exit status determines final success.
        return nil
    }
}
