import SwiftUI

struct AppStatusBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: AppExecutionState
    var compact = false
    private var tint: Color {
        switch state {
        case .running: return .green
        case .starting, .stopping, .waitingForUnlock: return .orange
        case .exited, .unknown: return .secondary
        }
    }
    var body: some View {
        HStack(spacing: 7) {
            Group {
                if state == .waitingForUnlock { Image(systemName: "lock.fill").font(.caption) }
                else { Circle().fill(tint).frame(width: 7, height: 7) }
            }
            .frame(width: 10, height: 14)
            .background {
                if state == .running && !reduceMotion { RunningHalo() }
            }
            Text(state.label).font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                .lineLimit(1)
                .contentTransition(.opacity)
        }
        .foregroundStyle(tint)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: state)
        .fixedSize(horizontal: compact, vertical: true)
        .help(state.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.label)
        .accessibilityHint(state.detail)
    }
}

struct ProjectAppStatus: View {
    @ObservedObject var store: RunnerStore
    let project: TrackedProject
    var compact = false

    var body: some View {
        AppStatusBadge(state: store.appState(for: project) ?? .unknown, compact: compact)
    }
}
