import SwiftUI

struct DeviceRunView: View {
    typealias Run = CompanionReply.Run
    let link: CompanionLink
    let project: CompanionReply.Project
    @Binding var showingPanel: Bool
    @Environment(\.scenePhase) private var phase
    @Binding var run: Run?
    @State private var selection: UUID?
    @State private var relaunch: Relaunch?
    @State private var upload: UploadReview?
    private struct UploadReview {
        let app: CompanionReply.Upload
        let revision: UUID
    }
    @State private var sending = false
    @State private var refreshing = false
    @State private var readID: UUID?
    @State private var error: String?
    @State private var commandError: String?

    private struct Relaunch {
        let device: Run.Device
        let revision: UUID
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if let run { start(run) } else { showingPanel = true }
            } label: {
                Image(systemName: "play.fill").frame(width: 36, height: 36)
            }
            .accessibilityLabel(run?.target(selection).map { "Run on \($0.name)" } ?? "Choose a device")
            .disabled(sending || refreshing || phase != .active || (error == nil && run?.busy != false))
            Button {
                if let run { send(.stop, revision: run.revision) }
            } label: {
                Image(systemName: "stop.fill").frame(width: 36, height: 36)
            }
            .accessibilityLabel(run?.stopLabel ?? "Stop")
            .disabled(sending || refreshing || phase != .active || error != nil || run?.stopLabel == nil)
            Button { showingPanel = true } label: {
                Group {
                    if sending || (error == nil && run?.busy != false) { ProgressView().controlSize(.small) }
                    else { Image(systemName: "iphone") }
                }
                .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Devices and run status")
            .accessibilityValue(run?.status ?? "")
        }
        .sheet(isPresented: $showingPanel) { devicePanel }
        .onChange(of: phase) { _, value in
            if value != .active {
                relaunch = nil
                upload = nil
                readID = nil
                refreshing = false
            }
        }
        .task(id: phase == .active ? showingPanel : nil) {
            guard phase == .active else { return }
            await read(refresh: showingPanel)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(run?.busy == true ? 2 : 5)) } catch { return }
                await read(refresh: false)
            }
        }
    }

    private var devicePanel: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView {
                        Label("Device runs unavailable", systemImage: "iphone")
                    } description: { Text(error) } actions: {
                        Button("Retry") { Task { await read(refresh: true) } }.disabled(refreshing)
                    }
                } else if let run {
                    panel(run)
                } else { ProgressView("Finding devices…") }
            }
            .navigationTitle("Run on Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { showingPanel = false } }
                ToolbarItem(placement: .primaryAction) {
                    if refreshing || sending { ProgressView() }
                    else {
                        Button("Refresh Devices", systemImage: "arrow.clockwise") {
                            Task { await read(refresh: true) }
                        }
                    }
                }
            }
            .alert("Upload to TestFlight?", isPresented: Binding(
                get: { upload != nil }, set: { if !$0 { upload = nil } }
            ), presenting: upload) { review in
                Button("Cancel", role: .cancel) {}
                Button("Archive & Upload") { send(.upload(review.app.id), revision: review.revision) }
            } message: { review in
                let app = review.app
                Text("\(project.name) · \(app.scheme) · \(app.configuration)\n\(app.bundleID)\nv\(app.version) (\(app.build))\n\nYour Mac will archive the current files and upload to App Store Connect. Xcode manages the uploaded build number.")
            }
            .confirmationDialog("Launch Again", isPresented: Binding(
                get: { relaunch != nil }, set: { if !$0 { relaunch = nil } }
            ), titleVisibility: .visible, presenting: relaunch) { command in
                Button("Launch Again") { send(.launchAgain(command.device.id), revision: command.revision) }
                Button("Cancel", role: .cancel) {}
            } message: { command in
                Text("Launch the installed app on \(command.device.name) without rebuilding.")
            }
        }
    }

    private func panel(_ run: Run) -> some View {
        let target = run.target(selection)
        let current = run.devices.first { $0.id == run.selected }
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(project.name).font(.headline)
                    Text([run.scheme, run.configuration].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        if run.busy { ProgressView().controlSize(.small) }
                        Text(run.build?.title ?? run.status).font(.title3.bold())
                            .foregroundStyle(run.build?.failed == true ? Color.red : .primary)
                        Spacer()
                        if run.warnings > 0 { Label("\(run.warnings)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        if run.errors > 0 { Label("\(run.errors)", systemImage: "xmark.octagon").foregroundStyle(.red) }
                    }
                    if let activity = run.build?.activity { Text(activity).font(.caption).foregroundStyle(.secondary) }
                    if let current { Text("Mac destination · \(current.name)").font(.caption).foregroundStyle(.secondary) }
                    if let message = run.message { Text(message).font(.callout).foregroundStyle(.secondary) }
                }
                .lineLimit(2).padding(.vertical, 4)
                if let label = run.stopLabel, let current {
                    Button(role: .destructive) {
                        send(.stop, revision: run.revision)
                    } label: { Label("\(label) · \(current.name)", systemImage: "stop.fill") }
                    .disabled(refreshing)
                }
            }
            if let commandError { Text(commandError).font(.callout).foregroundStyle(.red) }
            if let build = run.build, build.failed || !build.issues.isEmpty {
                BuildReportSection(report: build)
            }
            if let enabled = run.uploadsEnabled {
                Section {
                    Button("Upload to TestFlight…", systemImage: "icloud.and.arrow.up") {
                        send(.reviewUpload, revision: run.revision)
                    }
                    .disabled(!enabled || run.busy || refreshing)
                } footer: {
                    if !enabled {
                        Text("On your Mac, open the arrow beside this project’s iPhone icon and enable Allow TestFlight Uploads.")
                    } else if run.status == "Uploaded to App Store Connect" {
                        Text("Check TestFlight in App Store Connect for processing and tester availability.")
                    }
                }
            }
            Section("Physical devices") {
                if run.devices.isEmpty {
                    Text("Connect an iPhone or iPad to your Mac, then refresh.").foregroundStyle(.secondary)
                }
                ForEach(run.devices) { device in
                    Button {
                        selection = device.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name).font(.body.weight(.medium))
                                Text(device.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if target?.id == device.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(target?.id == device.id ? .isSelected : [])
                    .disabled(refreshing || !device.available)
                }
            }
        }
        .refreshable { await read(refresh: true) }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button {
                    start(run)
                } label: {
                    Label(target.map { "Run on \($0.name)" } ?? "Select a Device", systemImage: "play.fill")
                        .font(.headline).lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(target?.canRun != true)
                if let target, target.canLaunch {
                    Button("Launch Again") {
                        relaunch = Relaunch(device: target, revision: run.revision)
                    }
                }
            }
            .padding().background(.bar)
            .disabled(refreshing)
        }
        .disabled(sending || phase != .active)
    }

    private func apply(_ state: Run) {
        run = state
        error = nil
    }

    private func start(_ state: Run) {
        guard error == nil, let device = state.target(selection), device.canRun else {
            showingPanel = true
            return
        }
        send(.start(device.id), revision: state.revision)
    }

    private func read(refresh: Bool) async {
        guard phase == .active, !sending, relaunch == nil, upload == nil, refresh || readID == nil else { return }
        let id = UUID()
        readID = id
        refreshing = refresh
        defer { if readID == id { readID = nil; refreshing = false } }
        do {
            let reply = try await link.request(.init(action: .deviceRun(.status), project: project.id, rescan: refresh))
            guard !Task.isCancelled, readID == id else { return }
            if let state = reply.run { apply(state) }
            else { run = nil; error = reply.error ?? "Update XcodeRunner on your Mac." }
        } catch {
            guard !Task.isCancelled, readID == id else { return }
            run = nil
            self.error = "Check Wi-Fi and make sure your Mac is sharing this project."
        }
    }

    private func send(_ action: CompanionRequest.RunAction, revision: UUID) {
        guard !sending, !refreshing, phase == .active else { return }
        readID = nil
        sending = true
        commandError = nil
        Task {
            defer { sending = false }
            do {
                let reply = try await link.load(.deviceRun(action), project: project.id, revision: revision)
                if let state = reply.run {
                    apply(state)
                    if let app = reply.upload, phase == .active, showingPanel {
                        upload = UploadReview(app: app, revision: state.revision)
                    }
                }
            } catch {
                commandError = error.localizedDescription
                showingPanel = true
            }
        }
    }
}
