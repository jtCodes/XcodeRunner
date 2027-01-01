import SwiftUI

extension RunStatus {
    var tint: Color {
        switch self {
        case .failed, .discoveryFailed: return .red
        case .succeeded, .launched, .archived, .uploaded, .running: return .green
        case .exited, .disconnected: return .secondary
        case .locked, .unavailable, .stoppingApp: return .orange
        case .cancelled, .stopping, .queued, .needsScheme, .needsConfiguration, .needsDestination: return .secondary
        default: return .accentColor
        }
    }

    var symbol: String {
        switch self {
        case .failed, .discoveryFailed: return "xmark.octagon.fill"
        case .succeeded, .launched, .archived, .uploaded: return "checkmark.circle.fill"
        case .running: return "play.circle.fill"
        case .exited: return "stop.circle.fill"
        case .disconnected: return "bolt.slash.fill"
        case .locked: return "lock.fill"
        case .cancelled, .stopping, .stoppingApp: return "stop.circle.fill"
        case .queued: return "clock.fill"
        case .installing: return "arrow.down.app.fill"
        case .booting, .findingDevices, .needsDestination, .unavailable: return "iphone"
        case .launching, .ready: return "play.fill"
        case .preparingUpload, .analyzingUpload, .waitingForApple, .uploading, .finishingUpload: return "icloud.and.arrow.up.fill"
        case .preparingArchive, .archiving, .openingArchive: return "archivebox.fill"
        case .needsScheme, .needsConfiguration, .discovering: return "slider.horizontal.3"
        default: return "hammer.fill"
        }
    }
}

struct RunContentBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: RunStatus

    // Keep the same wash through each stage of a build, install and launch.
    private var color: Color {
        switch status {
        case .preparing, .building, .locating, .booting, .installing, .launching,
             .preparingArchive, .archiving, .openingArchive, .preparingUpload, .analyzingUpload, .waitingForApple, .uploading, .finishingUpload:
            return Color(red: 0.02, green: 0.17, blue: 0.35)
        case .running, .succeeded, .launched, .archived, .uploaded:
            return Color(red: 0.00, green: 0.24, blue: 0.18)
        case .failed, .discoveryFailed:
            return Color(red: 0.36, green: 0.02, blue: 0.06)
        case .locked, .unavailable, .needsScheme, .needsConfiguration, .needsDestination:
            return Color(red: 0.31, green: 0.17, blue: 0.02)
        case .ready, .discovering, .findingDevices, .queued:
            return Color(red: 0.12, green: 0.16, blue: 0.23)
        case .stopping, .stoppingApp, .exited, .disconnected, .cancelled:
            return .clear
        }
    }

    var body: some View {
        let dark = scheme == .dark
        LinearGradient(colors: [color.opacity(dark ? 0.9 : 0.13), color.opacity(dark ? 0.55 : 0.05)],
                       startPoint: .top, endPoint: .bottom)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: color)
            .opacity(contrast == .increased ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct RunStatusView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var timerWidth: CGFloat = 80
    let status: RunStatus
    let discoveryStarted: Date?
    var stats: AppStatsFeed?
    let progress: BuildProgress?
    let lastSuccess: Date?
    let queuePosition: Int?
    let firstError: BuildDiagnostic?
    let showOutput: (OutputDestination) -> Void

    private var statusAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.24)
    }

    private var linkColor: Color {
        if #available(macOS 15, *) {
            return Color.accentColor.mix(with: .primary, by: 0.4)
        }
        return .primary
    }

    var body: some View {
        VStack(spacing: 14) {
            // Keep the same panel alive across idle, active and finished states.
            let paused = discoveryStarted == nil && (progress == nil || progress?.finishedAt != nil)
            TimelineView(.animation(minimumInterval: 1, paused: paused)) { context in
                panel(at: context.date)
            }
            Divider()
        }
    }

    private var title: String {
        if status == .failed, let progress { return progress.failureTitle }
        if let queuePosition { return "Queued · #\(queuePosition)" }
        return status.rawValue
    }

    private var detail: String {
        switch status {
        case .uploaded: return "Check TestFlight in App Store Connect for processing status."
        case .queued: return "Starts automatically when the runner is free."
        case .needsScheme: return "Choose a scheme from the toolbar menu beside the version."
        case .needsConfiguration: return "Choose a configuration from the toolbar menu beside the version."
        case .needsDestination, .unavailable: return "Select an available device or simulator in the toolbar."
        case .discovering: return "Xcode may download Swift packages on first import."
        case .findingDevices: return "Checking available devices…"
        case .discoveryFailed: return "Check Build Output for details."
        case .stopping: return "Cancelling the current operation…"
        case .failed:
            if let firstError {
                return (firstError.locationLabel.map { $0 + " · " } ?? "") + firstError.message
            }
            return "Open Issues to see what went wrong."
        default: break
        }
        if let progress {
            if let end = progress.finishedAt {
                let timestamp = end.formatted(date: .abbreviated, time: .shortened)
                return progress.target + " · " + (status.showsAppState ? "Launched " : "") + timestamp
            }
            return progress.activityDescription()
        }
        if let lastSuccess {
            return "Last successful run " + lastSuccess.formatted(date: .abbreviated, time: .shortened)
        }
        return "Press ⌘R to build, install and launch."
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: status.symbol)
            .font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(status.tint)
            .frame(width: size, height: size)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(statusAnimation, value: status)
            .background {
                if status == .running && !reduceMotion {
                    RunningHalo().frame(width: size * 0.88, height: size * 0.88)
                }
            }
            .accessibilityHidden(true)
    }

    private func heading(compact: Bool) -> some View {
        let label = compact && status == .disconnected ? "Disconnected" : title
        return ZStack(alignment: .leading) {
            Text(label)
                .font(compact ? .title2.bold() : .title.bold())
                .lineLimit(1).minimumScaleFactor(compact ? 0.75 : 1)
                .id(label)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 4)),
                    removal: .identity))
        }
        .animation(statusAnimation, value: label)
        .accessibilityAddTraits(.isHeader)
    }

    private var subtitle: some View {
        Text(detail).font(.callout).foregroundStyle(.secondary)
            .truncationMode(.middle).help(detail)
    }

    private func timer(at date: Date) -> some View {
        // Keep ViewThatFits on the same layout when the timer appears or changes label.
        VStack(alignment: .trailing, spacing: 1) {
            Text(discoveryStarted.map { BuildProgress.duration(date.timeIntervalSince($0)) } ?? progress?.elapsed(at: date) ?? "0:00")
                .font(.system(.title, design: .rounded, weight: .medium)).monospacedDigit()
            Text(status.showsAppState ? "Time to launch" : "Elapsed time")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: timerWidth, alignment: .trailing)
        .lineLimit(1).minimumScaleFactor(0.8)
        .opacity(progress == nil && discoveryStarted == nil ? 0 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(progress == nil && discoveryStarted == nil)
    }

    private func panel(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    icon(size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 14) {
                            heading(compact: false).fixedSize()
                            if let stats {
                                // Pick the panel layout independently of the changing digit count.
                                ResourceReadout(feed: stats)
                                    .frame(idealWidth: 190, maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        subtitle.lineLimit(1).frame(idealWidth: 290, alignment: .leading)
                    }
                    .frame(minWidth: 290, maxWidth: .infinity, alignment: .leading)
                    timer(at: date)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        icon(size: 24)
                        heading(compact: true)
                        if let stats { ResourceReadout(feed: stats) }
                        Spacer(minLength: 0)
                        timer(at: date)
                    }
                    .frame(minHeight: 42)
                    subtitle.lineLimit(2).frame(minHeight: 32, alignment: .topLeading)
                }
            }
            phaseTrack
            // Reserve the action row without exposing stale counts or buttons.
            Color.clear.frame(height: 20).overlay {
                if discoveryStarted != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Press ⌘. to stop discovery.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                } else if let progress { metrics(progress, at: date) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var phaseTrack: some View {
        HStack(spacing: 6) {
            ForEach(progress?.phases ?? RunPhase.runSteps, id: \.self) { phase in
                let done = status.isSuccess || phase.rawValue < (progress?.phase ?? .preparing).rawValue
                let current = !done && phase == progress?.phase
                let active = current && status != .failed && status != .cancelled && status != .locked && status != .stopping
                let color: Color = done ? completedTint : status.tint
                let label = progress?.archiving == true && phase == .building ? "Archive" : phase.label
                VStack(alignment: .leading, spacing: 6) {
                    phaseBar(color: color, filled: done || current, active: active)
                    HStack(spacing: 4) {
                        if done {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(color)
                        } else if current {
                            Image(systemName: active ? "circle.inset.filled" : status.symbol).foregroundStyle(color)
                        }
                        Text(label).foregroundStyle(current ? .primary : .secondary)
                            .fontWeight(current ? .semibold : .regular)
                    }
                    .font(.caption).lineLimit(1).minimumScaleFactor(0.8).frame(height: 15)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue(done ? "Completed" : current ? title : "Pending")
            }
        }
    }

    private var completedTint: Color {
        switch status {
        case .succeeded, .launched, .running, .archived, .uploaded: return .green
        case .failed, .cancelled, .stopping, .stoppingApp, .locked, .exited, .disconnected: return .secondary
        default: return .accentColor.opacity(0.55)
        }
    }

    private func phaseBar(color: Color, filled: Bool, active: Bool) -> some View {
        Capsule().fill(.secondary.opacity(0.2))
            .overlay {
                color
                    .overlay {
                        if active && !reduceMotion { PhaseHighlight() }
                    }
                    .mask {
                        Rectangle()
                            .scaleEffect(x: filled ? 1 : 0, anchor: .leading)
                            .animation(statusAnimation, value: filled)
                    }
            }
            .clipShape(Capsule())
            .frame(height: 4)
    }

    private func metrics(_ progress: BuildProgress, at date: Date) -> some View {
        let quiet = date.timeIntervalSince(progress.lastOutput)
        let console = status.didLaunch
        let output = console ? "App Console" : "Build Output"
        let activities = progress.activities == 1 ? "1 activity" : "\(progress.activities) activities"
        let waiting = progress.finishedAt == nil && status != .locked && quiet >= 10
        return HStack(spacing: 10) {
            Button { showOutput(console ? .console : .build) } label: {
                HStack(spacing: 5) {
                    Image(systemName: console ? "waveform" : "terminal")
                    ViewThatFits(in: .horizontal) {
                        if waiting {
                            Text("No output for \(BuildProgress.duration(quiet))").fixedSize()
                            Text("Quiet \(BuildProgress.duration(quiet))").fixedSize()
                        } else if progress.activities > 0 {
                            Text("\(output) · \(activities)").fixedSize()
                            Text(console ? output : activities).fixedSize()
                        } else {
                            Text(output).fixedSize()
                        }
                    }
                }.frame(height: 20).contentShape(Rectangle())
            }
            .help("Show \(output)")
            .accessibilityHint("Show \(output)")
            Spacer(minLength: 0)
            issueButton(.warnings, count: progress.warnings)
            issueButton(.errors, count: progress.errors)
        }
        .buttonStyle(.plain)
        .foregroundStyle(linkColor)
        .font(.caption.monospacedDigit()).lineLimit(1)
    }

    private func issueButton(_ filter: DiagnosticFilter, count: Int) -> some View {
        let warning = filter == .warnings
        let label = "\(count) " + (warning ? "warning" : "error") + (count == 1 ? "" : "s")
        return Button { showOutput(.issues(filter)) } label: {
            HStack(spacing: 5) {
                Image(systemName: warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(count == 0 ? Color.secondary : warning ? .orange : .red)
                ViewThatFits(in: .horizontal) {
                    Text(label).fixedSize()
                    Text("\(count)").fixedSize()
                }
            }
            .frame(height: 20).contentShape(Rectangle())
        }
        .help("Show \(filter.rawValue.lowercased())")
        .accessibilityLabel(label)
    }
}

private struct ResourceReadout: View {
    @ObservedObject var feed: AppStatsFeed

    var body: some View {
        switch feed.state {
        case .inactive:
            EmptyView()
        case .waiting, .unavailable:
            let waiting = feed.state == .waiting
            let message = waiting ? "Waiting for stats…" : "Stats unavailable"
            ViewThatFits(in: .horizontal) {
                Text(message).fixedSize()
                Text(waiting ? "Stats…" : "No stats").fixedSize()
            }
            .font(.callout).foregroundStyle(.secondary)
            .help(waiting ? "Waiting for the first CPU and memory sample."
                  : "No CPU or memory sample arrived in the last six seconds. Readings resume automatically.")
        case .live(let stats):
            let cpu = stats.cpuPercent.formatted(.number.precision(.fractionLength(1))) + "%"
            let memory = "\(stats.footprintBytes / 1_000_000) MB"
            ViewThatFits(in: .horizontal) {
                readings(cpu, memory, labeled: true)
                readings(cpu, memory, labeled: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(cpu)
                    Text(memory)
                }.font(.caption.weight(.semibold).monospacedDigit()).fixedSize()
                Image(systemName: "cpu")
            }
            .foregroundStyle(.primary)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("CPU \(cpu), memory \(memory)")
            .help("CPU \(cpu) · Memory footprint \(memory)\n100% CPU is one fully used core.")
        }
    }

    private func readings(_ cpu: String, _ memory: String, labeled: Bool) -> some View {
        HStack(spacing: 10) {
            metric("CPU", value: cpu, labeled: labeled)
            Divider().frame(height: 13)
            metric("Memory", value: memory, labeled: labeled)
        }
        // Reserve space after both readings so larger values don't hide the labels.
        .frame(minWidth: labeled ? 214 : 132, alignment: .leading)
        .fixedSize()
    }

    private func metric(_ label: LocalizedStringKey, value: String, labeled: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if labeled { Text(label).font(.callout).foregroundStyle(.secondary) }
            Text(value).font(.body.weight(.semibold).monospacedDigit())
        }
    }
}

struct RunningHalo: View {
    var body: some View {
        Circle().stroke(.green, lineWidth: 2)
            .phaseAnimator([false, true]) { ring, expanded in
                ring.scaleEffect(expanded ? 1.15 : 1)
                    .opacity(expanded ? 0.05 : 0.28)
            } animation: { _ in
                .easeInOut(duration: 1.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// The sweep indicates activity. Xcode doesn't report a total work count.
private struct PhaseHighlight: View {
    @State private var traveling = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            LinearGradient(colors: [.clear, .white.opacity(0.55), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: width * 0.55)
                .offset(x: traveling ? width : -width * 0.55)
                .onAppear {
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                        traveling = true
                    }
                }
        }
    }
}
