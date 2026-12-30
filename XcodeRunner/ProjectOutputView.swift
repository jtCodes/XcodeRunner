import SwiftUI
import AppKit

struct ProjectOutputView: View {
    @ObservedObject var store: RunnerStore
    let projectID: UUID
    let width: CGFloat
    @State private var tab: OutputTab = .build
    @State private var buildLogs = LogDisplay()
    @State private var consoleLogs = LogDisplay()
    @AppStorage("XcodeRunner.outputVisible") private var expanded = true
    @AppStorage("XcodeRunner.outputHeight") private var savedHeight = 270.0
    let maximumContentHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStartHeight: CGFloat?
    @State private var dragHeight: CGFloat?
    @State private var hoveringDivider = false
    private var contentHeight: CGFloat { min(max(120, savedHeight), maximumContentHeight) }
    private var displayedHeight: CGFloat { dragHeight ?? (expanded ? contentHeight : 0) }
    private var collapseAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.2) }
    @State private var issueFilter: DiagnosticFilter = .all

    var body: some View {
        VStack(spacing: 0) {
            resizeHandle
            outputBar
            Divider()
            // Keep each native scroll view mounted so switching tabs preserves
            // its exact offset, including positions partway through wrapped lines.
            ZStack {
                ForEach(OutputTab.allCases, id: \.self) { item in
                    output(for: item)
                        .opacity(tab == item ? 1 : 0)
                        .allowsHitTesting(tab == item)
                        .accessibilityHidden(tab != item)
                }
            }
                .frame(height: max(120, displayedHeight))
                .frame(height: displayedHeight, alignment: .top)
                .clipped()
                .allowsHitTesting(expanded || dragHeight != nil)
                .accessibilityHidden(!expanded)
        }
        .animation(collapseAnimation, value: expanded)
        .onChange(of: store.outputNavigation?.id) { _, _ in
            guard let request = store.outputNavigation, request.projectID == projectID else { return }
            switch request.destination {
            case .build: tab = .build
            case .console: tab = .console
            case .issues(let filter): issueFilter = filter; tab = .issues
            }
            expanded = true
        }
        .onAppear {
            if store.statuses[projectID] == .failed, store.diagnostics[projectID]?.isEmpty == false {
                issueFilter = .errors; tab = .issues
            } else if store.consoles[projectID] != nil && store.activeID != projectID { tab = .console }
        }
        .onChange(of: store.consoles[projectID]?.id) { _, id in
            consoleLogs = LogDisplay()
            if id != nil { tab = .console }
        }
        .onChange(of: store.runIDs[projectID]) { _, _ in buildLogs = LogDisplay() }
        .onChange(of: store.activeID) { _, active in
            if active == projectID { tab = .build }
        }
    }

    private enum OutputTab: String, CaseIterable {
        case build = "Build", console = "Console", issues = "Issues"

        var symbol: String {
            switch self {
            case .build: return "hammer"
            case .console: return "terminal"
            case .issues: return "exclamationmark.triangle"
            }
        }
    }

    private var issues: [BuildDiagnostic] { store.diagnostics[projectID] ?? [] }
    private var console: AppConsoleSession? { store.consoles[projectID] }

    private var outputBar: some View {
        HStack(spacing: width < 520 ? 4 : 8) {
            HStack(spacing: 2) {
                ForEach(OutputTab.allCases, id: \.self) { item in
                    tabButton(item)
                }
            }
            .fixedSize()
            if tab != .issues { logStatus }
            Spacer(minLength: 0)
            if let branch = store.gitSnapshots[projectID]?.branch, width >= 820 || (!expanded && width >= 480) {
                Label(branch, systemImage: "arrow.triangle.branch")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 124, alignment: .trailing)
                    .layoutPriority(-1).help("Git branch: " + branch)
            }
            if expanded {
                if tab == .issues {
                    Picker("Show issues", selection: $issueFilter) {
                        ForEach(DiagnosticFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 110)
                } else if tab == .build || console != nil {
                    LogControls(display: tab == .build ? $buildLogs : $consoleLogs,
                                log: { (tab == .build ? store.logs[projectID] : console?.log) ?? ConsoleLog() },
                                console: tab == .console ? console : nil)
                }
            }
            Divider().frame(height: 14)
            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.up")
                    .font(.caption.weight(.semibold))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).modifier(ProjectControlHover())
            .help(expanded ? "Collapse output (⇧⌘Y)" : "Expand output (⇧⌘Y)")
            .accessibilityLabel(expanded ? "Collapse output" : "Expand output")
        }
        .lineLimit(1)
        .padding(.horizontal, width < 520 ? 8 : 12)
        .frame(height: 34)
    }

    private func tabButton(_ item: OutputTab) -> some View {
        let selected = tab == item
        let title = item == .issues ? "Issues (\(issues.count))" : item.rawValue
        return Button {
            tab = item
            expanded = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: item.symbol).frame(width: 14)
                if width >= 520 { Text(item.rawValue) }
                if item == .issues && !issues.isEmpty && width >= 350 {
                    Text(issues.count > 999 ? "999+" : "\(issues.count)").font(.caption2.monospacedDigit())
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(selected ? Color.primary : .secondary)
            .padding(.horizontal, width < 520 ? 6 : 8)
            .frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).modifier(ProjectControlHover())
        .frame(height: 34)
        .overlay(alignment: .bottom) {
            Capsule().fill(Color.accentColor).frame(height: 2).opacity(selected ? 1 : 0)
        }
        .help(title).accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var logStatus: some View {
        let paused = tab == .console ? !consoleLogs.following : !buildLogs.following
        let live = tab == .console ? store.appStates[projectID] == .running : store.activeID == projectID
        let status = paused ? "Paused" : tab == .console ? console?.status : live ? "Active" : nil
        if let status {
            HStack(spacing: 5) {
                Circle().frame(width: 6, height: 6)
                if width >= 615 { Text(status).truncationMode(.tail).frame(maxWidth: 86, alignment: .leading) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(paused ? Color.orange : live ? .green : .secondary)
            .help(status).accessibilityElement(children: .ignore).accessibilityLabel(status)
        }
    }

    @ViewBuilder private func output(for item: OutputTab) -> some View {
        switch item {
        case .issues:
            RunIssuesView(issues: issues, rootPath: store.projects.first { $0.id == projectID }?.rootPath ?? "",
                          filter: issueFilter)
        case .console:
            if let console {
                LiveConsoleView(console: console, display: $consoleLogs).id(console.id)
            } else {
                Text("Run the app to connect its live console.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .build:
            LogOutputView(log: store.logs[projectID] ?? ConsoleLog(), status: "Build and deployment logs",
                          placeholder: "Press ⌘R to start a build.", display: $buildLogs)
                .id(store.runIDs[projectID])
        }
    }

    private var resizeHandle: some View {
        Rectangle().fill(Color.clear)
            .frame(height: 6)
            .overlay(Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1), alignment: .top)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hoveringDivider else { return }
                hoveringDivider = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                if hoveringDivider { NSCursor.pop(); hoveringDivider = false }
                dragStartHeight = nil; dragHeight = nil
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartHeight == nil { dragStartHeight = expanded ? contentHeight : 0 }
                    dragHeight = min(maximumContentHeight, max(0, (dragStartHeight ?? 0) - value.translation.height))
                }
                .onEnded { value in
                    let proposed = (dragStartHeight ?? (expanded ? contentHeight : 0)) - value.translation.height
                    withAnimation(collapseAnimation) {
                        if proposed < 60 {
                            // Keep the last expanded height so reopening restores it.
                            expanded = false
                        } else {
                            savedHeight = min(maximumContentHeight, max(120, proposed))
                            expanded = true
                        }
                        dragHeight = nil; dragStartHeight = nil
                    }
                })
            .onTapGesture(count: 2) {
                withAnimation(collapseAnimation) { savedHeight = 270; expanded = true }
            }
            .accessibilityElement()
            .accessibilityLabel("Resize output panel")
            .accessibilityValue(expanded ? "\(Int(contentHeight)) points" : "Collapsed")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    if !expanded { expanded = true }
                    else { savedHeight = min(maximumContentHeight, contentHeight + 40) }
                case .decrement:
                    if contentHeight <= 120 { expanded = false }
                    else { savedHeight = max(120, contentHeight - 40) }
                @unknown default: break
                }
            }
    }
}

private struct LiveConsoleView: View {
    @ObservedObject var console: AppConsoleSession
    @Binding var display: LogDisplay

    var body: some View {
        LogOutputView(log: console.log, status: console.status,
                      placeholder: console.isRunning ? "Waiting for app output…" : console.status, display: $display)
    }
}
