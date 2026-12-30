import SwiftUI
import CoreImage.CIFilterBuiltins

struct CompanionSharingControl: View {
    @ObservedObject var store: RunnerStore
    @ObservedObject var host: CompanionHost
    let project: TrackedProject
    @Environment(\.openWindow) private var openWindow

    private var shared: Bool { host.roots[project.id] != nil }
    private var available: Bool { store.gitSnapshots[project.id] != nil }

    private var hint: String {
        if let error = host.error { return error }
        if shared { return "Stop sharing \(project.name) with paired devices" }
        if !available { return "Git unavailable for \(project.name)" }
        return "Share \(project.name) with paired devices" + (host.writable ? " (device runs and Git changes)" : " (device runs and Git review)")
    }

    var body: some View {
        HStack(spacing: 0) {
            Toggle(isOn: Binding(get: { shared }, set: { enabled in
                if enabled {
                    host.share(project.id, store: store)
                    if !host.paired || host.error != nil { openWindow(id: "companion") }
                } else { host.unshare(project.id) }
            })) {
                Image(systemName: shared ? "iphone.radiowaves.left.and.right" : "iphone")
                    .foregroundStyle(shared ? (host.ready ? Color.accentColor : Color.orange) : Color.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .toggleStyle(.button).buttonStyle(.plain)
            .modifier(ProjectControlHover())
            .disabled(!shared && !available)
            .accessibilityLabel("Share \(project.name) with iOS Companion")
            .help(hint)

            Menu {
                if let error = host.error { Text(error) }
                if host.sharing {
                    if shared {
                        Toggle("Allow Device Runs for \(project.name)", isOn: Binding(
                            get: { host.runAccess[project.id] != nil },
                            set: { host.allowRuns($0, for: project.id) }
                        ))
                        Toggle("Allow TestFlight Uploads for \(project.name)", isOn: Binding(
                            get: { host.runAccess[project.id]?.uploadsEnabled == true },
                            set: { host.allowUploads($0, for: project.id) }
                        )).disabled(host.runAccess[project.id] == nil)
                    }
                    Toggle("Allow Git changes for all shared projects", isOn: $host.writable)
                    Divider()
                    Button("Stop Sharing All", role: .destructive) { host.stop() }
                }
                Button("iOS Companion…") { openWindow(id: "companion") }
            } label: {
                Image(systemName: "chevron.down").font(.caption)
                    .frame(width: 16, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .modifier(ProjectControlHover())
            .accessibilityLabel("Companion sharing options")
            .help("Companion sharing options")
        }
        .fixedSize()
    }
}

struct CompanionWindow: View {
    @ObservedObject var store: RunnerStore
    @ObservedObject var host: CompanionHost
    @State private var selected = Set<UUID>()
    @State private var confirmForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("iOS Companion", systemImage: "iphone.and.arrow.forward").font(.title2.bold())
            if host.sharing {
                DisclosureGroup("Sharing \(host.roots.count) \(host.roots.count == 1 ? "project" : "projects")") {
                    projectList
                }
                permissions
                if host.ready {
                    if let link = host.invitation {
                        Text("Scan once on your iPhone or iPad over Wi-Fi. Keep this code private. It expires after five minutes or one use.")
                            .foregroundStyle(.secondary)
                        if let qr = Self.qr(link.code) {
                            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 202, height: 202)
                                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14))
                                .frame(maxWidth: .infinity).accessibilityLabel("One-time pairing code")
                        }
                        DisclosureGroup("Manual pairing code") {
                            Text(link.code).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        Button("Cancel Pairing") { host.cancelInvitation() }
                    } else {
                        if host.paired {
                            Text("Paired devices reconnect automatically when you open the companion on the same Wi-Fi network.")
                                .foregroundStyle(.secondary)
                        }
                        if let contact = host.lastContact {
                            Text("Last request \(contact, style: .relative) ago").foregroundStyle(.secondary)
                        }
                        Button(host.paired ? "Pair Another Device" : "Show Pairing Code") { host.invite() }
                    }
                } else { ProgressView("Starting local sharing…") }
                HStack {
                    Button("Stop Sharing") { host.stop() }
                    Text("Sharing stays on when you close this window.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Paired devices can review uncommitted files and repository history, and run shared projects on your Mac’s physical iPhones and iPads. Sharing continues when you close this window.")
                    .foregroundStyle(.secondary)
                projectList
                permissions
                Button("Start Sharing") {
                    let roots = store.gitSnapshots.filter { selected.contains($0.key) }.mapValues(\.repository)
                    host.start(store: store, roots: roots)
                }.buttonStyle(.borderedProminent).disabled(selected.isDisjoint(with: store.gitSnapshots.keys))
            }
            Button("Forget All Devices…", role: .destructive) { confirmForget = true }
                .confirmationDialog("Forget all paired devices?", isPresented: $confirmForget) {
                    Button("Forget All Devices", role: .destructive) { host.forgetDevices() }
                } message: {
                    Text("Sharing will stop. Each device will need a new pairing code to reconnect.")
                }
            if let error = host.error { Text(error).foregroundStyle(.orange) }
        }
        .padding(22).frame(width: 442).fixedSize(horizontal: false, vertical: true)
        .onAppear { selected = Set(store.selection.map { [$0] } ?? []) }
        .onChange(of: host.sharing) { _, sharing in
            if !sharing { selected.removeAll() }
        }
    }

    private var projectList: some View {
        List(store.sortedProjects) { project in
            let id = project.id
            Toggle(isOn: Binding(get: {
                host.sharing ? host.roots[id] != nil : selected.contains(id)
            }, set: { enabled in
                if host.sharing {
                    if enabled { host.share(id, store: store) } else { host.unshare(id) }
                } else if enabled { selected.insert(id) }
                else { selected.remove(id) }
            })) {
                VStack(alignment: .leading) {
                    Text(project.name).font(.headline)
                    Text(store.gitSnapshots[id]?.repository ?? "Git unavailable")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }.disabled(store.gitSnapshots[id] == nil && host.roots[id] == nil)
            if host.roots[id] != nil {
                Toggle("Allow Device Runs", isOn: Binding(
                    get: { host.runAccess[id] != nil },
                    set: { host.allowRuns($0, for: id) }
                ))
                .padding(.leading, 22)
                .help("Let paired devices see physical iPhones and iPads and build, install, launch or stop this project.")
                Toggle("Allow TestFlight Uploads", isOn: Binding(
                    get: { host.runAccess[id]?.uploadsEnabled == true },
                    set: { host.allowUploads($0, for: id) }
                ))
                .disabled(host.runAccess[id] == nil)
                .padding(.leading, 22)
                .help("Let paired devices upload this project to App Store Connect using this Mac’s signing settings.")
            }
        }.frame(height: host.sharing ? 132 : 155)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Allow Git changes", isOn: $host.writable)
            Text("Let all paired devices stage or discard changes, commit, switch branches and sync using your Mac’s Git credentials.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private static func qr(_ code: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}
