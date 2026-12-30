import SwiftUI
import VisionKit
import Vision
import AVFoundation

#if !os(iOS) || targetEnvironment(macCatalyst)
#error("XcodeRunnerMobile requires an iPhone or iPad destination.")
#endif

@main
struct MobileApp: App {
    @State private var pairing = MobilePairing()
    @Environment(\.scenePhase) private var phase

    private var supportsDevice: Bool {
        let process = ProcessInfo.processInfo
        if process.isiOSAppOnMac { return false }
        if #available(iOS 26.1, *), process.isiOSAppOnVision { return false }
        return true
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if !supportsDevice {
                    ContentUnavailableView("Requires iPhone or iPad", systemImage: "iphone.and.ipad",
                                           description: Text("Use XcodeRunner on your Mac."))
                } else if !pairing.restored {
                    if let error = pairing.error {
                        ContentUnavailableView {
                            Label("Pairing unavailable", systemImage: "key")
                        } description: { Text(error) } actions: {
                            Button("Retry") { pairing.restore() }
                            ForgetMacButton(pairing: pairing)
                        }
                    } else { ProgressView("Checking pairing…") }
                } else if let link = pairing.link {
                    if pairing.disconnected {
                        ContentUnavailableView {
                            Label("Disconnected", systemImage: "laptopcomputer")
                        } description: {
                            Text("Your Mac is still paired. XcodeRunner will reconnect on the next launch.")
                        } actions: {
                            Button("Reconnect") { pairing.reconnect() }.buttonStyle(.borderedProminent)
                            ForgetMacButton(pairing: pairing)
                        }
                    } else {
                        ProjectsView(link: link, pairing: pairing)
                    }
                } else {
                    PairView(pairing: pairing)
                }
            }
            .id(pairing.link?.name)
            .task(id: phase) { if supportsDevice && phase == .active { pairing.restore() } }
            .alert("Couldn’t forget Mac", isPresented: Binding(
                get: { pairing.restored && pairing.error != nil },
                set: { if !$0 { pairing.error = nil } }
            )) { Button("OK") {} } message: { Text(pairing.error ?? "") }
        }
    }
}

private struct ForgetMacButton: View {
    let pairing: MobilePairing
    @State private var confirming = false

    var body: some View {
        Button("Forget Mac", role: .destructive) { confirming = true }
            .confirmationDialog("Forget this Mac?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Forget Mac", role: .destructive) { pairing.forget() }
            } message: {
                Text("This device will need a new code to reconnect. Other paired devices won’t be affected.")
            }
    }
}

extension CompanionLink {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    func load(_ action: CompanionRequest.Action, project: UUID? = nil, revision: UUID? = nil) async throws -> CompanionReply {
        let reply: CompanionReply
        do {
            reply = try await request(.init(action: action, project: project, revision: revision))
        } catch {
            try Task.checkCancellation()
            throw Problem("Connection lost. Check Wi-Fi, Local Network access and sharing on your Mac. Refresh before retrying an action.")
        }
        if let error = reply.error { throw Problem(error) }
        return reply
    }
}

private struct PairView: View {
    let pairing: MobilePairing
    @State private var scanning = false
    @State private var code = ""
    @State private var error: String?
    @State private var connecting = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 62, weight: .light)).foregroundStyle(.tint)
                    .padding(.top, 48)
                Text("Connect to your Mac").font(.title.bold())
                Text("On your Mac, click the **iPhone icon** beside the project name to share over Wi-Fi. Scan once to reconnect automatically.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if DataScannerViewController.isSupported {
                    Button {
                        Task {
                            if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                                scanning = true
                            } else { error = "Camera unavailable. Allow camera access in Settings or paste the code." }
                        }
                    } label: {
                        Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                HStack {
                    SecureField("Manual pairing code", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button("Connect") { connect(code) }.disabled(code.isEmpty)
                }
                if connecting { ProgressView("Connecting…") }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
            }
            .disabled(connecting)
            .padding(24).frame(maxWidth: 470)
        }
        .frame(maxWidth: .infinity)
        .navigationTitle("XcodeRunner").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Scanner { value in
                    scanning = false
                    connect(value)
                }.navigationTitle("Scan Mac code").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Cancel") { scanning = false } }
            }
        }
    }

    private func connect(_ value: String) {
        guard !connecting else { return }
        guard let candidate = CompanionLink(code: value) else { error = "Invalid XcodeRunner code."; return }
        connecting = true
        error = nil
        Task {
            defer { connecting = false }
            do {
                let reply = try await candidate.load(.pair)
                try pairing.accept(reply)
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() } catch { DispatchQueue.main.async { found("") } }
        return scanner
    }
    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }
    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: ((String) -> Void)?
        init(found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in addedItems {
                guard let value = item.payloadStringValue, CompanionLink(code: value) != nil else { continue }
                found?(value)
                found = nil
                return
            }
        }
    }
}

private struct ProjectsView: View {
    let link: CompanionLink
    let pairing: MobilePairing
    @State private var review = ReviewState()

    var body: some View {
        List {
            if let projects = review.reply?.projects {
                Section("Shared by your Mac") {
                    ForEach(projects) { project in
                        NavigationLink {
                            RepositoryView(link: link, project: project)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "folder.fill").font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(project.name).font(.headline)
                                    Label(project.branch, systemImage: "arrow.triangle.branch")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(project.count == 0 ? "Clean" : "\(project.count) changed")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            }.padding(.vertical, 5)
                        }
                    }
                }
                if projects.isEmpty { Text("No shared projects available.") }
            }
        }
        .modifier(ReviewUpdates(state: review, link: link, target: .projects))
        .navigationTitle("Projects")
        .toolbar { Button("Disconnect") { pairing.disconnect() } }
    }
}
