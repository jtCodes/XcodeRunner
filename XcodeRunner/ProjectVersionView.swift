import SwiftUI

struct ProjectVersionView: View {
    let project: TrackedProject
    @State private var value: ProjectVersion?
    @State private var error: String?
    @State private var loading = false
    @State private var presented = false
    @State private var refresh = UUID()

    private var versionLabel: String {
        if loading { return "Reading…" }
        guard let value else { return error == nil ? "Version —" : "Version" }
        return "v\(value.version.isEmpty ? "—" : value.version) (\(value.build.isEmpty ? "—" : value.build))"
    }

    private var reason: String? { error ?? value?.unavailableReason }

    private var hint: String {
        if let reason { return reason }
        if let value { return "Edit version \(value.version) and build \(value.build)" }
        return loading ? "Reading version…" : "Choose a scheme to read its version."
    }

    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 4) {
                Text(versionLabel).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                if reason != nil { Image(systemName: "info.circle") }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity).frame(height: 22)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(loading || (value == nil && error == nil))
        .modifier(RunnerGlass(cornerRadius: 11, interactive: true))
        .accessibilityLabel(reason == nil ? "Edit Version and Build" : "Version details")
        .accessibilityValue(versionLabel)
        .help(hint)
        .contextMenu {
            Button("Refresh Version", systemImage: "arrow.clockwise") { refresh = UUID() }
                .disabled(loading || project.scheme.isEmpty)
        }
        .popover(isPresented: $presented, arrowEdge: .top) {
            if let value, value.editable {
                VersionEditor(value: value) { refresh = UUID() }
            } else if let reason {
                VStack(alignment: .leading, spacing: 10) {
                    Text(value == nil ? "Version unavailable" : "Read-only version").font(.headline)
                    Text(reason).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button("Refresh Version", systemImage: "arrow.clockwise") {
                        presented = false
                        refresh = UUID()
                    }
                }.padding(16).frame(width: 310)
            }
        }
        .task(id: "\(project.id)|\(project.scheme)|\(project.configuration)|\(refresh)") {
            presented = false
            value = nil; error = nil
            loading = !project.scheme.isEmpty
            guard loading else { return }
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await ProjectVersion.load(project)
                guard !Task.isCancelled else { return }
                value = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct VersionEditor: View {
    let value: ProjectVersion
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var version: String
    @State private var build: String
    @State private var error: String?

    init(value: ProjectVersion, saved: @escaping () -> Void) {
        self.value = value; self.saved = saved
        _version = State(initialValue: value.version); _build = State(initialValue: value.build)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Version & Build").font(.headline)
            Text("\(value.target) · \(value.configuration)").foregroundStyle(.secondary)
            if !value.saveDescription.isEmpty {
                Text(value.saveDescription).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Version").frame(width: 50, alignment: .leading)
                TextField("Version", text: $version)
                ForEach(Array(["Major", "Minor", "Patch"].enumerated()), id: \.offset) { index, title in
                    Button(title) { if let next = ProjectVersion.bumped(version, component: index) { version = next } }
                        .disabled(!ProjectVersion.valid(version))
                }
            }
            HStack {
                Text("Build").frame(width: 50, alignment: .leading)
                TextField("Build", text: $build)
                Button("+1") { if let next = ProjectVersion.bumped(build) { build = next } }
                    .disabled(!ProjectVersion.valid(build))
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(value.syncsConfigurations ? "Save & Sync" : "Save") {
                    do { try value.save(version: version, build: build); saved(); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(!ProjectVersion.valid(version) || !ProjectVersion.valid(build) || (version == value.version && build == value.build && !value.syncsConfigurations))
            }
        }.padding(18).frame(width: 420)
    }
}
