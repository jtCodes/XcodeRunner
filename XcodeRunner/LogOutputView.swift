import SwiftUI
import AppKit

/// Pausing freezes just the displayed snapshot. Capture continues in the session.
struct LogDisplay {
    var filter = ""
    var pausedLog: ConsoleLog?
    var following: Bool { pausedLog == nil }

    func visible(_ log: ConsoleLog) -> String {
        ConsoleText.filtered((pausedLog ?? log).formatted, query: filter)
    }
}

struct LogControls: View {
    @Binding var display: LogDisplay
    let log: () -> ConsoleLog
    let console: AppConsoleSession?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter", text: $display.filter)
                    .textFieldStyle(.plain).focused($focused)
                    .accessibilityLabel("Filter logs")
                if !display.filter.isEmpty {
                    Button { display.filter = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .help("Clear filter").accessibilityLabel("Clear filter")
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .frame(minWidth: 68, maxWidth: 180, minHeight: 24)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Color.accentColor : .clear))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .padding(.trailing, 3)

            let pauseTitle = display.following ? "Pause output" : "Resume output"
            Button {
                display.pausedLog = display.following ? log() : nil
            } label: {
                Image(systemName: display.following ? "pause.fill" : "play.fill")
                    .foregroundStyle(display.following ? Color.secondary : .orange)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .modifier(ProjectControlHover())
            .help(pauseTitle).accessibilityLabel(pauseTitle)
            Button { copy(display.visible(log())) } label: {
                Image(systemName: "doc.on.doc")
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .modifier(ProjectControlHover())
            .help("Copy visible logs").accessibilityLabel("Copy visible logs")
            Menu {
                Button("Copy All Logs", systemImage: "doc.on.doc") { copy(log().raw) }
                if let console {
                    Button("Clear Console", systemImage: "trash") {
                        console.clear()
                        if !display.following { display.pausedLog = ConsoleLog() }
                    }
                    Divider()
                    Button("Disconnect Console", systemImage: "stop", action: console.stop)
                        .disabled(!console.isRunning)
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .modifier(ProjectControlHover())
            .accessibilityLabel("Log actions").help("Log actions")
        }
        .buttonStyle(.plain)
        .font(.callout)
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct LogOutputView: View {
    let log: ConsoleLog
    let status: String
    let placeholder: String
    @Binding var display: LogDisplay

    var body: some View {
        let visible = display.visible(log)
        ZStack {
            NativeConsoleTextView(text: visible, follow: display.following, accessibilityLabel: status)
            .padding(.vertical, 6)
            if visible.isEmpty {
                Text(display.filter.isEmpty ? placeholder : "No matching log lines.")
                    .font(.callout).foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .clipped()
    }
}
