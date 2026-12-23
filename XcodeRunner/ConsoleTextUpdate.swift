import Foundation

/// Capture a line's time once, independently of when a viewer opens or filters it.
struct ConsoleLog {
    private(set) var raw = ""
    private(set) var formatted = ""
    private var partialTime = ""
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    private static let timestamp = try! NSRegularExpression(
        pattern: #"^(?:\d{4}-\d\d-\d\d[ T])?(\d\d:\d\d:\d\d)(?:\.(\d+))?(?:[+-]\d\d:?\d\d|Z)?(?:[ \t]|$)"#)

    mutating func append(_ chunk: String, receivedAt: Date = Date()) {
        guard !chunk.isEmpty else { return }
        let time = Self.clock.string(from: receivedAt)
        let input = chunk.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // A pipe read can split a timestamp, or any other part of a line.
        let partial = raw.suffix(from: raw.lastIndex(of: "\n").map { raw.index(after: $0) } ?? raw.startIndex)
        if !partial.isEmpty {
            let start = formatted.lastIndex(of: "\n").map { formatted.index(after: $0) } ?? formatted.startIndex
            formatted.removeSubrange(start...)
        }
        let lines = (String(partial) + input).split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if index > 0 { formatted += "\n" }
            guard !line.isEmpty else { continue }
            if index > 0 || partial.isEmpty { partialTime = time }
            formatted += Self.format(String(line), fallback: partialTime)
        }
        raw += input
        if raw.count > 250_000 { trim() }
    }

    private mutating func trim() {
        // Drop the same lines in both buffers, keeping the time of a partial first line.
        let tail = raw.suffix(200_000)
        let expired = raw[..<tail.startIndex]
        var start = formatted.startIndex
        for byte in expired.utf8 where byte == 10 {
            guard let newline = formatted[start...].firstIndex(of: "\n") else { break }
            start = formatted.index(after: newline)
        }
        let remaining = formatted[start...]
        if expired.last == "\n" {
            formatted = String(remaining)
        } else {
            let first = tail.prefix { $0 != "\n" }
            let rest = remaining.drop { $0 != "\n" }
            formatted = (first.isEmpty ? "" : String(remaining.prefix(14)) + first) + rest
        }
        raw = String(tail)
    }

    private static func format(_ line: String, fallback: String) -> String {
        let source = line as NSString
        guard let match = timestamp.firstMatch(in: line, range: NSRange(location: 0, length: source.length)) else {
            return fallback + "  " + line
        }
        let fraction = match.range(at: 2)
        let digits = fraction.location == NSNotFound ? "" : source.substring(with: fraction)
        let time = source.substring(with: match.range(at: 1)) + "." + (digits + "000").prefix(3)
        return time + "  " + source.substring(from: NSMaxRange(match.range))
    }
}

/// UTF-16 offsets match NSTextStorage's indexing, including emoji and Unicode.
struct ConsoleTextUpdate {
    var removedPrefix: Int
    var appended: String
    var replacesAll: Bool

    static func between(_ previous: String, and next: String) -> Self {
        let old = previous as NSString
        let new = next as NSString
        if new.hasPrefix(previous) {
            return Self(removedPrefix: 0, appended: new.substring(from: old.length), replacesAll: false)
        }
        // The session retains a bounded tail. Preserve its overlapping text and
        // remove only the expired prefix rather than rebuilding the text storage.
        if !next.isEmpty {
            let anchor = String(next.prefix(256))
            let match = old.range(of: anchor)
            if match.location != NSNotFound {
                let overlap = old.length - match.location
                if overlap <= new.length && new.hasPrefix(old.substring(from: match.location)) {
                    return Self(removedPrefix: match.location, appended: new.substring(from: overlap), replacesAll: false)
                }
            }
        }
        return Self(removedPrefix: old.length, appended: next, replacesAll: true)
    }
}
