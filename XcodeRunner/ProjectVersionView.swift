import SwiftUI

struct ProjectVersionView: View {
    let project: TrackedProject
    @State private var value: ProjectVersion?
    @State private var error: String?
    @State private var loading = false
    @State private var presented = false
    @Binding var refresh: UUID

    private var source: String { "\(project.id)|\(project.scheme)|\(project.configuration)" }

    private var versionLabel: String {
        if loading && value == nil { return "Reading…" }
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
        Button {
            // Never seed the editor's draft from a previous read.
            loading = true
            refresh = UUID()
            presented = true
        } label: {
            HStack(spacing: 4) {
                Text(versionLabel).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                if reason != nil { Image(systemName: "info.circle") }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 6)
            .frame(width: 86, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ProjectControlHover())
        .disabled(loading || (value == nil && error == nil))
        .accessibilityLabel(reason == nil ? "Edit Version and Build" : "Version details")
        .accessibilityValue(versionLabel)
        .help(hint)
        .contextMenu {
            Button("Refresh Version", systemImage: "arrow.clockwise") { refresh = UUID() }
                .disabled(loading || project.scheme.isEmpty)
        }
        .popover(isPresented: $presented, arrowEdge: .top) {
            VersionPopover(value: value, loading: loading, error: error) {
                presented = false
                refresh = UUID()
            }
        }
        .onChange(of: source) { _, _ in
            presented = false
            value = nil; error = nil
        }
        .task(id: "\(source)|\(refresh)") {
            loading = !project.scheme.isEmpty
            guard loading else { return }
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await ProjectVersion.load(project)
                guard !Task.isCancelled else { return }
                value = result
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                value = nil
                self.error = error.localizedDescription
            }
        }
    }
}

struct VersionPopover: View {
    let value: ProjectVersion?
    let loading: Bool
    let error: String?
    let refresh: () -> Void

    var body: some View {
        if loading {
            ProgressView("Reading version and build…")
                .controlSize(.small)
                .frame(width: 420, height: 180)
        } else if let value, value.editable, error == nil {
            VersionEditor(value: value, saved: refresh)
        } else if let reason = error ?? value?.unavailableReason {
            VStack(alignment: .leading, spacing: 10) {
                Text(value == nil ? "Version unavailable" : "Read-only version").font(.headline)
                Text(reason).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button("Refresh Version", systemImage: "arrow.clockwise", action: refresh)
            }.padding(16).frame(width: 310)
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
                    do { try value.save(version: version, build: build); saved() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(!ProjectVersion.valid(version) || !ProjectVersion.valid(build) || (version == value.version && build == value.build && !value.syncsConfigurations))
            }
        }.padding(18).frame(width: 420)
    }
}
