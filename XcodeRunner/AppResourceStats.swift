import Combine
import Darwin
import Foundation

struct AppResourceStats: Equatable {
    let cpuPercent: Double
    let footprintBytes: UInt64
}

struct SimulatorCounters {
    let start: UInt64
    let cpu: UInt64
    let time: UInt64
    let footprint: UInt64

    static func read(pid: pid_t) -> Self? {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard result == 0 else { return nil }
        // Both CPU counters and mach_absolute_time use the same Mach timebase.
        return Self(start: usage.ri_proc_start_abstime, cpu: usage.ri_user_time + usage.ri_system_time,
                    time: mach_absolute_time(), footprint: usage.ri_phys_footprint)
    }

    func change(since previous: Self) -> AppResourceStats? {
        guard start == previous.start, time > previous.time, cpu >= previous.cpu else { return nil }
        return AppResourceStats(cpuPercent: 100 * Double(cpu - previous.cpu) / Double(time - previous.time),
                                footprintBytes: footprint)
    }
}

/// Consume only complete, valid records. Ordinary app output passes through immediately.
struct DeviceStatsStream {
    private var pending = ""

    // New reporters use printable delimiters. Older runs used a record separator,
    // which some console bridges strip. A remote and a local PTY may each add CR.
    private static let prefixes = ["[XCR1:", "\u{1e}XCR1:", "XCR1:"]

    mutating func consume(_ input: String, latest: inout AppResourceStats?) -> String {
        guard !input.isEmpty else { return "" }
        let text = pending + input
        pending = ""
        var rest = text[...]
        var visible = ""
        while let tag = rest.range(of: "XCR1:", options: .literal) {
            var start = tag.lowerBound
            if start > rest.startIndex {
                let preceding = rest.index(before: start)
                if rest[preceding] == "[" || rest[preceding] == "\u{1e}" { start = preceding }
            }
            visible += rest[..<start]
            let candidate = rest[tag.upperBound...].prefix(96)
            guard let newline = candidate.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) else {
                if candidate.count < 96 { pending = String(rest[start...]); return visible }
                visible += rest[start..<tag.upperBound]
                rest = rest[tag.upperBound...]
                continue
            }
            var payload = candidate[..<newline]
            while payload.last == "\r" { payload.removeLast() }
            let bracketed = rest[start] == "["
            if bracketed && payload.last == "]" { payload.removeLast() }
            else if bracketed {
                visible += rest[start..<tag.upperBound]
                rest = rest[tag.upperBound...]
                continue
            }
            let fields = payload.split(separator: ":", omittingEmptySubsequences: false)
            if fields.count == 2, let cpu = UInt64(fields[0]), let memory = UInt64(fields[1]), memory > 0 {
                latest = AppResourceStats(cpuPercent: Double(cpu) / 10, footprintBytes: memory)
                rest = rest[rest.index(after: newline)...]
            } else {
                visible += rest[start..<tag.upperBound]
                rest = rest[tag.upperBound...]
            }
        }
        // Hold only a possible split marker, never an entire unterminated log line.
        for length in stride(from: 5, through: 1, by: -1) {
            let tail = rest.suffix(length)
            if !tail.isEmpty && Self.prefixes.contains(where: { $0.hasPrefix(tail) }) {
                pending = String(tail)
                rest = rest.dropLast(tail.count)
                break
            }
        }
        return visible + rest
    }

    mutating func finish() -> String { defer { pending = "" }; return pending }
}

/// Independent from the console's high-frequency text publisher.
@MainActor
final class AppStatsFeed: ObservableObject {
    enum State: Equatable {
        case inactive, waiting, live(AppResourceStats), unavailable
    }
    @Published private(set) var state: State = .inactive
    var latest: AppResourceStats? {
        if case let .live(value) = state { return value }
        return nil
    }
    private var previous: SimulatorCounters?
    private var nextSample = ContinuousClock.now
    private var expires: ContinuousClock.Instant?

    func begin(at now: ContinuousClock.Instant = .now) {
        guard state == .inactive else { return }
        state = .waiting
        expires = now + .seconds(6)
    }

    func sampleSimulator(_ pid: pid_t) {
        let now = ContinuousClock.now
        guard now >= nextSample else { return }
        nextSample = now + .seconds(2)
        guard let sample = SimulatorCounters.read(pid: pid) else { unavailable(); return }
        if let previous {
            // Never start measuring a different process if macOS reuses this PID.
            guard let stats = sample.change(since: previous) else { unavailable(); return }
            receive(stats)
        }
        previous = sample
    }

    func receive(_ stats: AppResourceStats) {
        state = .live(stats)
        expires = .now + .seconds(6)
    }

    func expireIfNeeded(at now: ContinuousClock.Instant = .now) {
        if let expires, now >= expires { unavailable() }
    }

    private func unavailable() {
        expires = nil
        if state != .unavailable { state = .unavailable }
    }

    func clear() {
        expires = nil
        previous = nil
        state = .inactive
    }
}

enum DeviceStatsBuild {
    static func arguments(in derivedData: URL, runner: CommandRunner) async throws -> [String] {
        guard let source = Bundle.main.url(forResource: "DeviceStats.c", withExtension: "txt") else {
            throw RunnerError.message("Device Stats reporter missing from XcodeRunner. Disable Device Stats to build without it.")
        }
        let folder = derivedData.appendingPathComponent("XcodeRunnerStats")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let object = folder.appendingPathComponent("DeviceStats.o")
        _ = try await runner.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios13.0",
            "-Os", "-x", "c", "-c", source.path, "-o", object.path])
        // Expand to an empty setting for framework, extension and host-tool targets.
        return ["OTHER_LDFLAGS=$(inherited) $(XCR_STATS_$(PLATFORM_NAME)_$(WRAPPER_EXTENSION))",
                "XCR_STATS_iphoneos_app=\"\(object.path)\""]
    }
}
