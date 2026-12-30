import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct TestFlightUploadView: View {
    @ObservedObject var store: RunnerStore
    let project: TrackedProject
    @Binding private var versionRefresh: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var settings: TestFlightSettings
    @State private var useKey: Bool
    @State private var review: (plan: TestFlightPlan, version: ProjectVersion)?
    @State private var matchingArchive: URL?
    @State private var reuseArchive = false
    @State private var showingVersion = false
    @State private var reading = true
    @State private var reload = UUID()
    @State private var error: String?

    init(store: RunnerStore, project: TrackedProject, versionRefresh: Binding<UUID>) {
        self.store = store
        self.project = project
        _versionRefresh = versionRefresh
        let saved = project.testFlight ?? TestFlightSettings()
        _settings = State(initialValue: saved)
        _useKey = State(initialValue: saved.usesKey)
    }

    private var preferences: TestFlightSettings {
        useKey ? settings : TestFlightSettings(configuration: settings.configuration)
    }
    private var plan: TestFlightPlan? {
        guard review?.plan.preview.configuration == settings.configuration else { return nil }
        return review?.plan
    }
    private var canEdit: Bool {
        guard let current = store.projects.first(where: { $0.id == project.id }) else { return false }
        return current.scheme == project.scheme && store.canArchive(current)
    }
    private var ready: Bool {
        canEdit && !reading && !showingVersion && plan != nil && preferences.valid && (!useKey || settings.usesKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Upload to TestFlight", systemImage: "icloud.and.arrow.up")
                .font(.title2.bold())
            Form {
                Section {
                    LabeledContent("Project", value: project.name)
                    LabeledContent("Scheme", value: project.scheme)
                    Picker("Configuration", selection: $settings.configuration) {
                        ForEach(Array(Set(project.configurations + [settings.configuration])).sorted(), id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    if let plan {
                        LabeledContent("Bundle ID", value: plan.preview.bundleID)
                        LabeledContent("Signing team", value: plan.team)
                        LabeledContent("Version") {
                            Button {
                                refreshReview()
                                showingVersion = true
                            } label: {
                                Label("\(plan.preview.version) (\(plan.preview.build))", systemImage: "pencil")
                                    .monospacedDigit()
                            }
                            .buttonStyle(.borderless)
                            .disabled(reading || !canEdit)
                            .help("Edit version and build for \(settings.configuration)")
                            .popover(isPresented: $showingVersion) {
                                VersionPopover(value: review?.version, loading: reading, error: error) {
                                    showingVersion = false
                                    versionRefresh = UUID()
                                    refreshReview()
                                }
                                .disabled(!canEdit)
                            }
                        }
                        if let matchingArchive {
                            Toggle("Use saved archive", isOn: $reuseArchive)
                                .help(matchingArchive.path)
                            if reuseArchive {
                                Text(matchingArchive.lastPathComponent).font(.caption.monospaced())
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    } else if let error {
                        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                        Button("Retry", action: refreshReview)
                    } else {
                        HStack { ProgressView().controlSize(.small); Text("Checking app settings…") }
                    }
                }
                Section {
                    Picker("Signing", selection: $useKey) {
                        Text("Xcode account").tag(false)
                        Text("App Store Connect API key").tag(true)
                    }
                    if useKey {
                        LabeledContent("Private key") {
                            Button(settings.usesKey ? URL(fileURLWithPath: settings.keyPath).lastPathComponent : "Choose .p8 file…") {
                                chooseKey()
                            }
                        }
                        TextField("Key ID", text: $settings.keyID)
                        TextField("Issuer ID", text: $settings.issuerID)
                        if !settings.usesKey || !settings.valid {
                            Text("Choose a readable .p8 file and enter its key ID and issuer UUID.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    if reuseArchive {
                        Text("Uploads the saved build without rebuilding. Later edits are excluded. Check App Store Connect for an existing upload before retrying.")
                    } else {
                        Text("This archives the current files on your Mac and uploads to App Store Connect. Xcode manages signing and the uploaded build number. Apple processes the build before it appears in TestFlight.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save Settings") { save(upload: false) }.disabled(!ready)
                Button(reuseArchive ? "Upload Saved Archive" : "Archive & Upload") { save(upload: true) }.disabled(!ready)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 490, height: useKey ? 575 : 475)
        .task(id: "\(settings.configuration)|\(reload)") {
            reading = true
            error = nil
            reuseArchive = false
            matchingArchive = nil
            defer { if !Task.isCancelled { reading = false } }
            do {
                let result = try await TestFlightPlan.review(project, settings: settings)
                guard !Task.isCancelled else { return }
                matchingArchive = result.plan.matchingArchive(for: project)
                review = result
            } catch {
                guard !Task.isCancelled else { return }
                showingVersion = false
                review = nil
                self.error = String(error.localizedDescription.prefix(400))
            }
        }
    }

    private func refreshReview() {
        reading = true
        reload = UUID()
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "p8") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.keyPath = url.path
        settings.keyID = url.deletingPathExtension().lastPathComponent.components(separatedBy: "_").last ?? ""
    }

    private func save(upload: Bool) {
        guard ready, let plan else { return }
        let saved = preferences
        var request = TestFlightPlan(projectID: project.id, settings: saved, team: plan.team, preview: plan.preview)
        if upload && reuseArchive {
            guard let matchingArchive, plan.matchingArchive(for: project) == matchingArchive else {
                refreshReview()
                return
            }
            request.savedArchive = matchingArchive
        }
        store.update(project.id) { $0.testFlight = saved }
        dismiss()
        if upload, !store.startUpload(request) {
            store.message = "The project changed. Review the upload again."
        }
    }
}
