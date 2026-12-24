import SwiftUI

struct ReviewUpdates: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let state: ReviewState
    let link: CompanionLink
    let target: ReviewTarget
    var paused = false

    private func update(visit: Bool) async {
        guard phase == .active, !paused else { return }
        await state.update(target, visit: visit) { try await link.request($0) }
    }

    func body(content: Content) -> some View {
        content
            .disabled(state.checking || state.error != nil)
            .overlay {
                if let error = state.error {
                    ContentUnavailableView {
                        Label("Review unavailable", systemImage: "arrow.triangle.2.circlepath")
                    } description: { Text(error) } actions: {
                        Button("Retry") { Task { await update(visit: true) } }.disabled(state.checking)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
                } else if state.checking {
                    ProgressView("Checking Mac…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial)
                }
            }
            .refreshable { await update(visit: true) }
            .task(id: phase == .active && !paused ? target : nil) {
                guard phase == .active, !paused else { return }
                await update(visit: true)
                while !Task.isCancelled {
                    if case .commit = target, state.error == nil { return }
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    await update(visit: false)
                }
            }
            .onDisappear { state.invalidate() }
    }
}
