import SwiftUI

struct GitCommitControl: View {
    @ObservedObject var store: RunnerStore
    let projectID: UUID
    let snapshot: GitChanges.Snapshot
    let filter: String
    let onCommit: () -> Void

    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Field { case summary, details }
    @FocusState private var focusedField: Field?
    @State private var expanded = false
    @State private var submitting = false
    @State private var summary = ""
    @State private var details = ""

    private var staged: [FileChange] { snapshot.changes.filter(\.staged) }
    private var canCommit: Bool {
        store.canEditGit(projectID) && !submitting && !staged.isEmpty && snapshot.localBranch != nil
            && !snapshot.changes.contains(where: \.conflicted)
            && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(expanded ? 0.12 : 0)
                .onTapGesture { present(false) }
                .allowsHitTesting(expanded)
                .accessibilityHidden(true)
            Group {
                if #available(macOS 26, *) {
                    GlassEffectContainer {
                        if expanded {
                            composer
                                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                                .glassEffectID("commit", in: glass)
                                .glassEffectTransition(.matchedGeometry)
                        } else {
                            trigger
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .glassEffectID("commit", in: glass)
                                .glassEffectTransition(.matchedGeometry)
                        }
                    }
                } else {
                    ZStack(alignment: .bottom) {
                        if expanded { composer } else { trigger }
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private var trigger: some View {
        let count = staged.count
        return Button { present(true) } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle")
                Text(count == 0 ? "Commit" : "Commit \(count) \(count == 1 ? "file" : "files")")
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Write a commit message for \(snapshot.branch)")
    }

    private var composer: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                Text(snapshot.branch).font(.headline).truncationMode(.middle).help(snapshot.branch)
                Spacer(minLength: 0)
                selectionStatus.font(.callout).fixedSize()
            }
            .lineLimit(1)
            input("Commit summary", text: $summary, field: .summary)
            input("Description (optional)", text: $details, field: .details)
            HStack {
                Spacer()
                Button("Cancel") { present(false) }.keyboardShortcut(.cancelAction)
                Button(submitting ? "Committing…" : "Commit", action: commit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCommit)
            }
        }
        .padding(14)
        .frame(maxWidth: 420)
        .contentShape(Rectangle())
        .disabled(submitting)
    }

    private func input(_ title: String, text: Binding<String>, field: Field) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let focused = focusedField == field
        return TextField(title, text: text, axis: field == .details ? .vertical : .horizontal)
            .lineLimit(field == .details ? 2 : 1, reservesSpace: true)
            .textFieldStyle(.plain)
            .scrollContentBackground(.hidden)
            .focusEffectDisabled()
            .focused($focusedField, equals: field)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.07), in: shape)
            .overlay {
                shape.strokeBorder(focused ? Color.accentColor : .primary.opacity(0.12), lineWidth: focused ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture { focusedField = field }
    }

    @ViewBuilder private var selectionStatus: some View {
        let files = staged
        let hidden = filter.isEmpty ? 0 : files.filter { !$0.displayPath.localizedCaseInsensitiveContains(filter) }.count
        if snapshot.changes.contains(where: \.conflicted) {
            Text("Resolve conflicts first").foregroundStyle(.orange)
        } else if snapshot.localBranch == nil {
            Text("Choose a branch").foregroundStyle(.orange)
        } else if files.isEmpty {
            Text("Check files to stage them").foregroundStyle(.secondary)
        } else if hidden > 0 {
            Text("\(files.count) staged · \(hidden) hidden").foregroundStyle(.orange)
                .help("This commit includes staged files hidden by the filter.")
        } else {
            Text("\(files.count) staged").foregroundStyle(.secondary)
        }
    }

    private func present(_ value: Bool) {
        guard !submitting else { return }
        if !value { focusedField = nil }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.32)) {
            expanded = value
        }
    }

    private func commit() {
        guard canCommit else { return }
        submitting = true
        Task {
            let success = await store.performGit(.commit(summary, details), for: projectID, snapshot: snapshot)
            submitting = false
            guard success else { return }
            present(false)
            summary = ""
            details = ""
            onCommit()
        }
    }
}
