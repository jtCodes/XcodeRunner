import SwiftUI
import AppKit

struct MenuBarStatusIcon: View {
    @ObservedObject var store: RunnerStore
    @Environment(\.colorScheme) private var colorScheme

    private var indicator: (symbol: String?, tint: NSColor, description: String) {
        if let id = store.activeID, let project = store.projects.first(where: { $0.id == id }) {
            let status = store.statuses[id] ?? .preparing
            let symbol: String
            if store.waitingForUnlockID == id { symbol = "lock.fill" }
            else if status == .installing { symbol = "arrow.down" }
            else if status == .launching || status == .booting { symbol = "play.fill" }
            else { symbol = "hammer.fill" }
            return (symbol, .systemOrange, "XcodeRunner · \(project.name): \(status.rawValue)")
        }
        let last = store.lastFinishedID
        let status = last.flatMap { store.statuses[$0] }
        if status == .failed {
            return ("exclamationmark", .systemRed, "XcodeRunner · Build or run failed. Open for details.")
        }
        if let stopping = store.projects.first(where: { store.appStates[$0.id] == .stopping }) {
            return ("stop.fill", .systemOrange, "XcodeRunner · Stopping \(stopping.name)")
        }
        let running = store.projects.filter { store.appStates[$0.id] == .running }
        if !running.isEmpty {
            return ("play.fill", .systemGreen, "XcodeRunner · App running: " + running.map(\.name).joined(separator: ", "))
        }
        if let last, store.appStates[last] == .exited {
            return ("stop.fill", .systemGray, "XcodeRunner · App exited")
        }
        if status == .cancelled { return ("stop.fill", .systemGray, "XcodeRunner · Run cancelled") }
        if status?.isSuccess == true {
            return ("checkmark", .systemGreen, "XcodeRunner · Last build operation succeeded; no app currently tracked as running")
        }
        return (nil, .clear, "XcodeRunner · Ready")
    }
    var body: some View {
        let indicator = indicator
        // Render one NSImage because MenuBarExtra labels do not reliably retain
        // arbitrary SwiftUI overlay layouts when promoted into the status item.
        Image(nsImage: MenuBarIconRenderer.image(symbol: indicator.symbol, tint: indicator.tint, dark: colorScheme == .dark))
            .renderingMode(.original)
            .help(indicator.description)
            .accessibilityLabel(indicator.description)
    }
}

