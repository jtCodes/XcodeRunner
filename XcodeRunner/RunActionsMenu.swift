import SwiftUI

struct RunActionsMenu: View {
    @ObservedObject var store: RunnerStore
    let project: TrackedProject

    var body: some View {
        Button("Launch Again", systemImage: "arrow.clockwise") { store.launchAgain(project) }
            .disabled(store.activeID != nil || !store.canLaunch(project))
        Button("Archive & Open", systemImage: "archivebox") { store.archive(project) }
            .disabled(!store.canArchive(project))
        Button("Upload to TestFlight…", systemImage: "icloud.and.arrow.up") { store.pendingUpload = project }
            .disabled(!store.canArchive(project))
        Button("Open Last Archive", systemImage: "clock.arrow.circlepath") { store.openLastArchive(project) }
            .disabled(project.lastArchivePath == nil)
            .help(project.lastArchivePath ?? "Create an archive first")
    }
}
