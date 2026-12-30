import SwiftUI
import AppKit

#if !os(macOS)
#error("XcodeRunner requires a native macOS destination.")
#endif

@main
struct XcodeRunnerApp: App {
    @StateObject private var store = RunnerStore()
    @Environment(\.openWindow) private var openWindow
    @AppStorage("XcodeRunner.outputVisible") private var outputVisible = true
    @NSApplicationDelegateAdaptor(RunnerAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView().environmentObject(store)
                .onAppear { appDelegate.store = store }
        }
        .defaultSize(width: 1120, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandMenu("Run") {
                Button("Run Selected Project") { store.runSelectedProject() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!store.canRunSelectedProject)
                Button("Stop") {
                    if let project = store.selected { store.stop(project) }
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(store.selected.flatMap { store.stopAction(for: $0) } == nil)
                Button("Launch Again") {
                    if let project = store.selected { store.launchAgain(project) }
                }
                .disabled(store.activeID != nil || !(store.selected.map { store.canLaunch($0) } ?? false))
                Divider()
                Button("Archive → Open in Xcode Organizer") {
                    if let project = store.selected { store.archive(project) }
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(store.selected.map { !store.canArchive($0) } ?? true)
                Button("Upload to TestFlight…") { store.pendingUpload = store.selected }
                    .disabled(store.selected.map { !store.canArchive($0) } ?? true)
                Button("Open Last Archive in Xcode") {
                    if let project = store.selected { store.openLastArchive(project) }
                }.disabled(store.selected?.lastArchivePath == nil)
            }
            CommandGroup(after: .toolbar) {
                Toggle("Expand Output", isOn: $outputVisible)
                    .keyboardShortcut("y", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Project…") { store.addProject() }.keyboardShortcut("o", modifiers: .command)
                Button("iOS Companion…") { openWindow(id: "companion") }
            }
        }
        Window("iOS Companion", id: "companion") {
            CompanionWindow(store: store, host: store.companion)
        }
        .windowResizability(.contentSize)
        MenuBarExtra {
            MenuBarRunnerView(store: store)
                .onAppear { appDelegate.store = store }
        } label: {
            MenuBarStatusIcon(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class RunnerAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: RunnerStore?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { store?.shutdown() }
}
