import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var store: RunnerStore
    @State private var reviewChange: FileChange?
    @State private var showDestinations = false
    @State private var versionRefresh = UUID()
    @State private var toolbarWidths = ToolbarWidths(available: 660)
    @State private var selectedProjectIDs: Set<UUID> = []
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let project = store.selected {
                let status = store.status(for: project)
                HSplitView {
                    dashboard(project, status: status).frame(minWidth: 320)
                    if let change = reviewChange, store.gitSnapshots[project.id]?.changes.contains(where: { $0.path == change.path }) == true {
                        // Keep the split pane stable while the file-specific review resets.
                        Color(nsColor: .textBackgroundColor)
                            .overlay {
                                GitReviewView(store: store, project: project, change: change) { reviewChange = nil }
                                    .id("\(project.id)|\(change.path)")
                            }
                            .frame(minWidth: 360, idealWidth: 620, maxWidth: 1200)
                    }
                }
                .background {
                    RunContentBackground(status: status)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .ignoresSafeArea(.container, edges: .top)
                }
                .onGeometryChange(for: ToolbarWidths.self) { ToolbarWidths(available: $0.size.width) } action: {
                    toolbarWidths = $0
                }
            } else { emptyState }
        }
        .navigationTitle("XcodeRunner")
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(minWidth: 980, minHeight: 680)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if let project = store.selected {
                    let run = store.activeID == nil || store.activeID == project.id ? "Run" : "Queue Run"
                    let stop = store.stopAction(for: project)
                    Button(run, systemImage: "play.fill") { store.enqueue(project.id) }
                        .labelStyle(.iconOnly)
                        .disabled(!store.canRun(project))
                        .help(run + " (⌘R)")
                        .contextMenu { RunActionsMenu(store: store, project: project) }
                    Button(stop?.rawValue ?? "Stop", systemImage: "stop.fill") { store.stop(project) }
                        .labelStyle(.iconOnly)
                        .disabled(stop == nil)
                        .help((stop?.rawValue ?? "Stop") + " (⌘.)")
                }
            }
            let title = ToolbarItem(placement: .navigation) {
                if let project = store.selected { projectTitle(project) }
            }
            if #available(macOS 26, *) {
                title.sharedBackgroundVisibility(.hidden)
            } else {
                title
            }
            ToolbarItem(placement: .navigation) {
                if let project = store.selected {
                    CompanionSharingControl(store: store, host: store.companion, project: project)
                }
            }
            ToolbarItem(placement: .principal) {
                if let project = store.selected {
                    HStack(spacing: 0) {
                        destinationPicker(project)
                        Divider().frame(height: 16)
                        ProjectAppStatus(store: store, project: project, compact: toolbarWidths.compact)
                            .frame(width: toolbarWidths.compact ? 98 : 108, alignment: .leading)
                            .padding(.leading, toolbarWidths.compact ? 6 : 12)
                    }
                    .padding(.horizontal, toolbarWidths.compact ? 3 : 6)
                    .fixedSize()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if let project = store.selected {
                    projectControls(project)
                }
            }
        }
        .onChange(of: store.selection) { _, _ in reviewChange = nil }
        .sheet(item: $store.pendingUpload) { project in
            TestFlightUploadView(store: store, project: project, versionRefresh: $versionRefresh)
        }
        .sheet(item: $store.pendingImport) { review in
            ProjectImportReviewView(review: review, cancel: store.cancelImportReview, confirm: store.confirmImport)
                .interactiveDismissDisabled()
        }
        .alert("XcodeRunner", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Text("XcodeRunner")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)

            List(selection: $selectedProjectIDs) {
                Section("Projects · \(store.projects.count)") {
                    ForEach(store.sortedProjects) { project in
                        HStack(alignment: .top, spacing: 10) {
                            ProjectIconView(project: project)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(project.name).font(.system(.body, weight: .medium)).lineLimit(1)
                                let status = store.status(for: project)
                                HStack(spacing: 4) {
                                    if store.activeID == project.id {
                                        ProgressView().controlSize(.mini)
                                    } else if status != .ready {
                                        Image(systemName: status.symbol).foregroundStyle(status.tint)
                                    }
                                    Text(status.rawValue).foregroundStyle(.secondary).lineLimit(1)
                                }.font(.caption)
                            }
                            Spacer(minLength: 0)
                            let count = store.gitSnapshots[project.id]?.changes.count ?? 0
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.branch")
                                Text("\(count)").monospacedDigit()
                            }
                            .font(.caption)
                            .frame(width: 48, alignment: .trailing)
                            .opacity(count > 0 ? 1 : 0)
                            .accessibilityHidden(count == 0)
                            .accessibilityLabel("\(count) uncommitted Git files")
                            .help("\(count) uncommitted Git files")
                        }.padding(.vertical, 4).tag(project.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .contextMenu(forSelectionType: UUID.self) { ids in
                Button(ids.count == 1 ? "Remove Project" : "Remove Selected Projects", systemImage: "trash", role: .destructive) {
                    store.removeProjects(ids)
                }.disabled(store.removableProjectIDs(from: ids).isEmpty)
            }
            .onDeleteCommand { store.removeProjects(selectedProjectIDs) }
            .task(id: selectedProjectIDs) {
                let ids = selectedProjectIDs
                // AppKit-backed List can write selection while reconciling rows.
                // Publish the detail selection after that view update completes.
                await Task.yield()
                guard !Task.isCancelled, selectedProjectIDs == ids else { return }
                if let current = store.selection, ids.contains(current) { return }
                let next = store.sortedProjects.first { ids.contains($0.id) }?.id
                if store.selection != next { store.selection = next }
            }
            .onAppear { syncProjectSelection() }
            .onChange(of: store.selection) { _, _ in syncProjectSelection() }
            .onChange(of: store.projects.map(\.id)) { _, ids in
                selectedProjectIDs.formIntersection(ids)
                syncProjectSelection()
            }
            Divider()
            HStack(spacing: 6) {
                Button { store.addProject() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(store.importing)
                .help("Add Project…").accessibilityLabel("Add Project")
                Button { store.removeProjects(selectedProjectIDs) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.removableProjectIDs(from: selectedProjectIDs).isEmpty)
                .help("Remove selected projects from the list; files stay on disk")
                .accessibilityLabel("Remove Selected Projects")
                Spacer(minLength: 8)
                if store.importing {
                    ProgressView().controlSize(.small)
                    Text(store.importStatus ?? "Importing…")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(store.importStatus ?? "Importing projects")
                } else if selectedProjectIDs.count > 1 {
                    Text("\(selectedProjectIDs.count) selected").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }.navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
    }

    private func syncProjectSelection() {
        if let current = store.selection {
            if !selectedProjectIDs.contains(current) { selectedProjectIDs = [current] }
        } else { selectedProjectIDs = [] }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "hammer").font(.system(size: 48, weight: .light)).foregroundStyle(.tint)
            Text("From changes to your iPhone.").font(.largeTitle.bold())
            Text("Run your app once in Xcode.\nThen add it here for future runs.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Add Your First Project", systemImage: "plus") { store.addProject() }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(store.importing)
            if store.importing { ProgressView(store.importStatus ?? "Importing projects…").controlSize(.small) }
            Text("Local builds · Manual runs · Apple’s command-line tools")
                .font(.caption).foregroundStyle(.tertiary).padding(.top, 12)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dashboard(_ project: TrackedProject, status: RunStatus) -> some View {
        GeometryReader { geometry in
            // Reserve the scrollbar lane for the whole dashboard, even when its content fits.
            let gutter = scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            VStack(spacing: 0) {
                GitPanel(store: store, project: project, reviewChange: $reviewChange,
                         contentWidth: max(0, geometry.size.width - gutter)) {
                    RunStatusView(status: status, discoveryStarted: store.discoveryStarted[project.id],
                        stats: status == .running ? store.consoles[project.id]?.stats : nil,
                        progress: status.showsProgress ? store.buildProgress[project.id] : nil,
                        lastSuccess: project.lastSuccess,
                        queuePosition: store.queue.firstIndex(of: project.id).map { $0 + 1 },
                        firstError: status == .failed ? store.diagnostics[project.id]?.first { $0.severity == .error } : nil,
                        showOutput: { store.showOutput(project.id, $0) })
                    if status == .discoveryFailed || status == .failed, let advice = store.setupAdvice[project.id] {
                        Label(advice, systemImage: "wrench.and.screwdriver")
                            .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if status == .discoveryFailed || (status == .needsScheme && project.schemes.isEmpty) {
                        Text("Run the app once in Xcode, then return here and refresh schemes.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Open in Xcode") {
                                Task {
                                    do {
                                        _ = try await CommandRunner().run("/usr/bin/xcrun", ["xed", project.containerPath], timeout: 30)
                                    } catch { store.message = error.localizedDescription }
                                }
                            }
                            Button("Refresh Schemes") { Task { await store.refreshSchemes(project.id) } }
                                .disabled(store.discovering.contains(project.id))
                            Button("Build Output") { store.showOutput(project.id, .build) }
                        }
                    }
                    deviceNotice
                }
                ProjectOutputView(store: store, projectID: project.id, width: geometry.size.width,
                    maximumContentHeight: max(120, geometry.size.height - 230))
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .id(project.id)
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }

    private func projectTitle(_ project: TrackedProject) -> some View {
        let path = (project.rootPath as NSString).abbreviatingWithTildeInPath
        return Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.containerPath)])
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(project.name).font(.headline).truncationMode(.tail)
                Text(path).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
            }
            .lineLimit(1)
            .frame(maxWidth: toolbarWidths.project, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(project.name)\nShow in Finder: \(project.rootPath)")
        .accessibilityLabel("Show \(project.name) in Finder")
        .accessibilityValue(project.rootPath)
    }

    private func projectControls(_ project: TrackedProject) -> some View {
        let discovering = store.discovering.contains(project.id)
        let locked = store.activeID == project.id || store.queue.contains(project.id)
        let scheme = project.scheme.isEmpty ? "Choose scheme" : project.scheme
        let configuration = project.configuration.isEmpty ? "Choose configuration" : project.configuration
        let settings = "\(scheme) · \(configuration)"
        return HStack(spacing: 0) {
            ProjectVersionView(project: project, refresh: $versionRefresh)
                .id(project.id)
                .disabled(locked)
            Divider().frame(height: 16)
            Menu {
                if discovering {
                    Text("Finding schemes…")
                } else {
                    settingsMenu("Scheme", selection: binding(project, \.scheme),
                                 choices: project.schemes, suggested: store.recommendedSchemes[project.id])
                        .disabled(locked)
                }
                settingsMenu("Configuration", selection: binding(project, \.configuration),
                             choices: project.configurations)
                    .disabled(locked || discovering)
                Toggle("Device Stats (Debug)", isOn: Binding(
                    get: { project.deviceStatsEnabled == true },
                    set: { enabled in store.update(project.id) { $0.deviceStatsEnabled = enabled } }
                ))
                .help("Link a CPU and memory reporter on the next physical-device Debug run. Simulator stats are automatic.")
                .disabled(locked)
                Divider()
                RunActionsMenu(store: store, project: project)
                Divider()
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.containerPath)])
                }
                Button("Refresh Schemes", systemImage: "arrow.clockwise") {
                    Task { await store.refreshSchemes(project.id) }
                }.disabled(locked || discovering)
                Divider()
                Button("Remove Project", systemImage: "trash", role: .destructive) { store.remove(project.id) }
                    .disabled(locked)
            } label: {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: settings).fixedSize()
                    HStack(spacing: 4) {
                        Text(scheme).truncationMode(.middle).frame(minWidth: toolbarWidths.compact ? 44 : 54)
                        Text("·").fixedSize()
                        Text(configuration).layoutPriority(1)
                    }
                }
                .font((toolbarWidths.compact ? Font.caption : .callout).weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(maxWidth: toolbarWidths.settings)
            .modifier(ProjectControlHover())
            .accessibilityLabel("Project settings and actions")
            .accessibilityValue(settings)
            .help("Scheme: \(scheme)\nConfiguration: \(configuration)")
        }
        .padding(.horizontal, 4)
        .fixedSize()
    }

    private func destinationPicker(_ project: TrackedProject) -> some View {
        let selected = store.destinations.first { $0.id == project.destinationID }
        let name = selected?.name ?? (project.destinationID.isEmpty ? "Choose a destination" : "Device unavailable")
        return Button { showDestinations.toggle() } label: {
            HStack(spacing: toolbarWidths.compact ? 4 : 7) {
                Image(systemName: selected?.kind == .simulator ? "iphone.gen3" : "iphone")
                    .foregroundStyle(.secondary).frame(width: 14)
                Text(name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, toolbarWidths.compact ? 4 : 12)
            .frame(width: toolbarWidths.destination, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(store.activeID == project.id || store.queue.contains(project.id))
        .help("Run destination for \(project.name) · \(name)")
        .popover(isPresented: $showDestinations, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Run Destination").font(.headline)
                    Spacer()
                    if store.loadingDevices { ProgressView().controlSize(.small) }
                }.padding(16)
                List {
                    Button("Choose a destination") {
                        store.update(project.id) { $0.destinationID = "" }
                        showDestinations = false
                    }
                    if !project.destinationID.isEmpty && selected == nil {
                        Text("Saved device unavailable").foregroundStyle(.secondary)
                    }
                    Section("Devices") {
                        ForEach(store.destinations.filter { $0.kind == .device }) { device in
                            destinationMenuItem(device, project: project)
                        }
                    }
                    Section("Simulators") {
                        ForEach(store.destinations.filter { $0.kind == .simulator }) { device in
                            destinationMenuItem(device, project: project)
                        }
                    }
                }.listStyle(.inset)
                if let message = store.deviceMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        .help(message).padding(12)
                } else if store.destinations.isEmpty && !store.loadingDevices {
                    Text("No devices found. Connect and unlock your iPhone.")
                        .font(.caption).foregroundStyle(.secondary).padding(12)
                }
            }
            .frame(width: 340, height: 390)
            .task { await store.refreshDevices() }
        }
        .onChange(of: project.id) { _, _ in showDestinations = false }
    }

    private func destinationMenuItem(_ device: RunDestination, project: TrackedProject) -> some View {
        Button {
            store.update(project.id) { $0.destinationID = device.id }
            showDestinations = false
        } label: {
            HStack {

            if device.id == project.destinationID {
                Label(device.label + (device.kind == .simulator ? " · " + device.detail : ""), systemImage: "checkmark")
            } else { Text(device.label + (device.kind == .simulator ? " · " + device.detail : "")) }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var deviceNotice: some View {
        if let message = store.deviceMessage {
            DisclosureGroup(SetupIssue.identify(message)?.advice ?? "Device discovery needs attention") {
                Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.font(.caption)
        } else if store.destinations.isEmpty && !store.loadingDevices {
            Text("Connect and trust your iPhone, enable Developer Mode, then open the destination list.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func settingsMenu(_ title: String, selection: Binding<String>, choices: [String],
                              suggested: String? = nil) -> some View {
        let current = selection.wrappedValue
        return Menu(current.isEmpty ? title : "\(title) · \(current)") {
            Picker(title, selection: selection) {
                Text(title == "Scheme" ? "Choose an app scheme" : "Choose configuration").tag("")
                if !current.isEmpty && !choices.contains(current) {
                    Text("\(current) · Unavailable").tag(current)
                }
                ForEach(pickerOptions(choices), id: \.self) { name in
                    Text(name + (name == suggested ? " · Suggested" : "")).tag(name)
                }
            }
            .labelsHidden().pickerStyle(.inline)
        }
    }

    private func pickerOptions(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func binding(_ project: TrackedProject, _ keyPath: WritableKeyPath<TrackedProject, String>) -> Binding<String> {
        // Selection and tags use the same render snapshot. A live-store getter
        // could return an empty/new value while old rows are being reconciled.
        Binding(get: { project[keyPath: keyPath] }, set: { value in
            guard let current = store.projects.first(where: { $0.id == project.id }), current[keyPath: keyPath] != value else { return }
            store.update(project.id) { $0[keyPath: keyPath] = value }
        })
    }
}

private struct ToolbarWidths: Equatable {
    let project: CGFloat
    let destination: CGFloat
    let settings: CGFloat
    let compact: Bool

    init(available: CGFloat) {
        // At minimum width the 980 pt window can have a 320 pt sidebar.
        let extra = max(0, available - 660)
        // Keep space for the fixed-width companion control, including when sharing is off.
        project = min(208, 64 + floor(extra * 0.38))
        destination = min(204, 80 + floor(extra * 0.30))
        settings = min(192, 104 + floor(extra * 0.20))
        compact = available < 840
    }
}

struct ProjectControlHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.primary.opacity(enabled && hovered ? 0.10 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
    }
}
