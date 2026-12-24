import SwiftUI

struct GitPanel<Header: View>: View {
    @ObservedObject var store: RunnerStore
    let project: TrackedProject
    @Binding var reviewChange: FileChange?
    let contentWidth: CGFloat
    @ViewBuilder let header: () -> Header
    @State private var showingHistory = false
    @State private var filter = ""
    @State private var feedback: String?

    var body: some View {
        let snapshot = store.gitSnapshots[project.id]
        let showCommit = !showingHistory && snapshot?.changes.isEmpty == false
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header()
                workspace
            }
            .padding(16)
            .padding(.bottom, showCommit ? 56 : 0)
            .frame(width: contentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .bottom) {
            if showCommit, let snapshot {
                GitCommitControl(store: store, projectID: project.id, snapshot: snapshot, filter: filter) {
                    filter = ""
                    feedback = "Committed"
                }
                .id(snapshot.branch)
            }
        }
    }

    @ViewBuilder private var workspace: some View {
        if let snapshot = store.gitSnapshots[project.id] {
            GitWorkspace(store: store, project: project, snapshot: snapshot, reviewChange: $reviewChange,
                         showingHistory: $showingHistory, filter: $filter, feedback: $feedback)
                .id(snapshot.repository)
        } else if let error = store.scanErrors[project.id] {
            HStack {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                Spacer()
                Button("Retry") { store.scan(project.id) }
            }
        } else {
            ProgressView("Reading Git status…").controlSize(.small)
        }
    }
}

private struct GitWorkspace: View {
    @ObservedObject var store: RunnerStore
    let project: TrackedProject
    let snapshot: GitChanges.Snapshot
    @Binding var reviewChange: FileChange?
    @State private var branches = GitBranches()
    @State private var branchError: String?
    @Binding var showingHistory: Bool
    @Binding var filter: String
    @Binding var feedback: String?
    @State private var newBranch = ""
    @State private var creating = false
    @State private var switching: Destination?
    @State private var push: GitTracking?
    @State private var lastFetch: Date?

    private struct Destination {
        let name: String
        let remote: GitTracking?
        func action(_ policy: BranchChanges) -> GitAction {
            if let remote { return .track(remote, policy) }
            return .switchTo(name, policy)
        }
    }

    private var enabled: Bool { store.canEditGit(project.id) }
    private var shown: [FileChange] {
        filter.isEmpty ? snapshot.changes : snapshot.changes.filter { $0.displayPath.localizedCaseInsensitiveContains(filter) }
    }
    private var remote: String? {
        branches.upstream?.remote ?? (branches.remotes.contains("origin") ? "origin" : branches.remotes.first)
    }
    private var publishTarget: GitTracking? {
        guard let name = snapshot.localBranch, let remote, snapshot.head != nil else { return nil }
        return branches.upstream ?? GitTracking(remote: remote, branch: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            HStack(spacing: 16) {
                tab("Changes", history: false)
                tab("History", history: true)
                Spacer(minLength: 0)
                if let operation = store.gitOperation, operation.id == project.id {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(operation.title + "…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else if let feedback {
                    Text(feedback).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if branches.ahead > 0 || branches.behind > 0 {
                    Text("↑\(branches.ahead)  ↓\(branches.behind)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("\(branches.ahead) outgoing, \(branches.behind) incoming")
                }
            }.overlay(alignment: .bottom) { Divider() }
            if let branchError {
                Text(branchError).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            } else if snapshot.changes.contains(where: \.conflicted) {
                Text("Resolve conflicts in your editor and mark them resolved in Git before committing or switching branches.")
                    .font(.caption).foregroundStyle(.orange)
            } else if branches.ahead > 0 && branches.behind > 0 {
                Text("The branches have diverged. Merge or rebase outside XcodeRunner before pushing.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if showingHistory {
                GitHistoryView(snapshot: snapshot)
            } else if snapshot.changes.isEmpty {
                HStack {
                    Label("Working tree clean", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    Spacer()
                    if let saved = branches.stashes.first {
                        Button("Restore stash") { run(.restore(saved)) }.disabled(!enabled)
                            .help("Apply the latest XcodeRunner stash on this branch and keep its backup.")
                    }
                }.padding(.vertical, 6)
            } else {
                selectionBar
                LazyVStack(spacing: 1) {
                    ForEach(shown) { file in fileRow(file) }
                }
                if shown.isEmpty { Text("No matching files").foregroundStyle(.secondary) }
            }
        }
        .controlSize(.small)
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { feedback = nil }
        }
        .task(id: snapshot.id) {
            do {
                let result = try await GitRepository(snapshot: snapshot).branches()
                guard !Task.isCancelled else { return }
                branches = result
                branchError = nil
            } catch {
                if !Task.isCancelled { branchError = error.localizedDescription }
            }
        }
        .onChange(of: snapshot.branch) { _, _ in
            branches = GitBranches()
            filter = ""; reviewChange = nil; lastFetch = nil
        }
        .onChange(of: snapshot.changes) { _, changes in
            if !changes.contains(where: { $0.path == reviewChange?.path }) { reviewChange = nil }
        }
        .alert("Create branch", isPresented: $creating) {
            TextField("Branch name", text: $newBranch)
            Button("Cancel", role: .cancel) {}
            Button("Create and Switch") { run(.create(newBranch)) }.disabled(newBranch.isEmpty)
        } message: {
            Text("Start from \(snapshot.branch) and keep your current edits.")
        }
        .confirmationDialog("Switch from \(snapshot.branch) to \(switching?.name ?? "")?",
                            isPresented: .init(get: { switching != nil }, set: { if !$0 { switching = nil } }),
                            titleVisibility: .visible, presenting: switching) { destination in
            Button("Bring Changes to \(destination.name)") { run(destination.action(.carry)) }
            if snapshot.localBranch != nil && snapshot.head != nil {
                Button("Stash Changes on \(snapshot.branch) and Switch") { run(destination.action(.stash)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Switching affects the whole repository. Git will refuse to overwrite your edits. Stashing saves tracked and untracked changes for you to restore on this branch.")
        }
        .alert("Push to \(push?.label ?? "")?",
               isPresented: .init(get: { push != nil }, set: { if !$0 { push = nil } }),
               presenting: push) { target in
            Button("Cancel", role: .cancel) {}
            Button(branches.upstream == nil ? "Publish Branch" : "Push") {
                run(.push(target, publish: branches.upstream == nil))
            }
        } message: { _ in
            Text("Send commits from \(snapshot.branch) through \(String(snapshot.head?.prefix(8) ?? "")) to the remote. Uncommitted files stay local.")
        }
    }

    private func tab(_ title: String, history: Bool) -> some View {
        let selected = showingHistory == history
        return Button {
            showingHistory = history
            if history { reviewChange = nil }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.callout.weight(.semibold))
                if !history {
                    Text("\(snapshot.changes.count)").font(.caption2.monospacedDigit())
                        .padding(.horizontal, 5).padding(.vertical, 1).background(.quaternary, in: Capsule())
                }
            }
            .foregroundStyle(selected ? Color.primary : .secondary)
            .frame(height: 28).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Capsule().fill(Color.accentColor).frame(height: 2).opacity(selected ? 1 : 0) }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func run(_ action: GitAction) {
        Task {
            feedback = nil
            guard await store.performGit(action, for: project.id, snapshot: snapshot) else { return }
            switch action {
            case .fetch(let remote):
                lastFetch = Date()
                feedback = "Fetched \(remote)"
            case .pull: lastFetch = Date(); feedback = "Pulled changes"
            case .push(let target, _): feedback = "Pushed to \(target.label)"
            case .restore: feedback = "Stash applied"
            default: break
            }
        }
    }

    private func select(_ destination: Destination) {
        if snapshot.changes.isEmpty && URL(fileURLWithPath: project.rootPath).resolvingSymlinksInPath().path == snapshot.repository {
            run(destination.action(.requireClean))
        } else {
            switching = destination
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            branchMenu
            Spacer(minLength: 0)
            if let remote {
                ViewThatFits(in: .horizontal) {
                    syncControls(remote, compact: false)
                    syncControls(remote, compact: true)
                }.disabled(!enabled).layoutPriority(1)
            }
            Button { store.scan(project.id) } label: {
                Image(systemName: "arrow.clockwise").frame(width: 22, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).modifier(ProjectControlHover()).help("Refresh local Git status")
        }
        .lineLimit(1)
        .frame(height: 28)
    }

    private var branchMenu: some View {
        Menu {
            Button("New Branch…", systemImage: "plus") { newBranch = ""; creating = true }
                .disabled(snapshot.head == nil)
            Section("Local branches") {
                ForEach(branches.local, id: \.self) { name in
                    Button {
                        select(Destination(name: name, remote: nil))
                    } label: {
                        if name == snapshot.localBranch { Label(name, systemImage: "checkmark") }
                        else { Text(verbatim: name) }
                    }.disabled(name == snapshot.localBranch)
                }
            }
            let tracking = branches.remote.filter { !branches.local.contains($0.branch) }
            if !tracking.isEmpty {
                Menu("Remote branches") {
                    ForEach(tracking, id: \.label) { target in
                        Button(target.label) { select(Destination(name: target.branch, remote: target)) }
                    }
                }
            }
            if !branches.stashes.isEmpty {
                Menu("Restore stash on \(snapshot.branch)") {
                    ForEach(branches.stashes, id: \.self) { hash in
                        Button(String(hash.prefix(8))) { run(.restore(hash)) }
                    }
                }
            }
            if branches.remotes.count > 1 {
                Menu("Fetch from") {
                    ForEach(branches.remotes, id: \.self) { name in Button(name) { run(.fetch(name)) } }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                Text(snapshot.branch).font(.headline).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minWidth: 106, maxWidth: 220, alignment: .leading)
            .frame(height: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .disabled(!enabled)
        .help("Current branch · \(snapshot.branch)\n\(snapshot.repository)")
    }

    private func syncControls(_ remote: String, compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button { run(.fetch(remote)) } label: {
                Label("Fetch \(remote)", systemImage: "icloud.and.arrow.down")
            }
            .help("Fetch \(remote)" + (lastFetch.map { "\nLast fetched " + $0.formatted() } ?? ""))
            if let upstream = branches.upstream, branches.behind > 0 {
                Button { run(.pull(upstream)) } label: {
                    Label("Pull \(branches.behind)", systemImage: "arrow.down")
                }.disabled(branches.ahead > 0).help("Fast-forward from \(upstream.label)")
            }
            if let target = publishTarget {
                let publish = branches.upstream == nil || branches.gone
                let title = publish ? "Publish branch" : branches.ahead > 0 ? "Push \(branches.ahead)" : "Push"
                Button { push = target } label: {
                    Label(title, systemImage: "arrow.up")
                }
                .disabled(!publish && (branches.ahead == 0 || branches.behind > 0))
                .help("\(title) to \(target.label)")
            }
        }
        .labelStyle(GitControlLabel(compact: compact))
        .fixedSize()
    }

    private var selectionBar: some View {
        let files = shown.filter { !$0.conflicted }
        let all = !files.isEmpty && files.allSatisfy { $0.staged && !$0.unstaged }
        return HStack(spacing: 8) {
            checkButton(selected: all, mixed: !all && files.contains(where: \.staged),
                        help: all ? "Unstage matching files" : "Stage matching files") {
                run(all ? .unstage(files) : .stage(files))
            }.disabled(!enabled || files.isEmpty)
            Text("\(shown.count) changed \(shown.count == 1 ? "file" : "files")")
                .font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            TextField("Filter files", text: $filter).frame(minWidth: 64, maxWidth: 170)
                .overlay(alignment: .trailing) {
                    if !filter.isEmpty {
                        Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).padding(.trailing, 4).help("Clear filter")
                    }
                }
        }.padding(.horizontal, 6)
    }

    private func checkButton(selected: Bool, mixed: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: mixed ? "minus.square.fill" : selected ? "checkmark.square.fill" : "square")
                .foregroundStyle(selected || mixed ? Color.accentColor : .secondary)
                .font(.system(size: 15)).frame(width: 18, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
            .accessibilityValue(mixed ? "Partially staged" : selected ? "Staged" : "Unstaged")
    }

    private func fileRow(_ change: FileChange) -> some View {
        HStack(spacing: 8) {
            checkButton(selected: change.staged, mixed: change.staged && change.unstaged,
                        help: (change.staged ? "Unstage " : "Stage ") + change.path) {
                run(change.staged ? .unstage([change]) : .stage([change]))
            }.disabled(!enabled || change.conflicted)
            Button { reviewChange = change } label: {
                HStack(spacing: 8) {
                    fileName(change).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Text(change.detail).font(.caption).foregroundStyle(.secondary)
                            changeEditTime(change)
                            changeLineCounts(change)
                        }.fixedSize()
                        changeLineCounts(change)
                    }.layoutPriority(-1)
                    Image(systemName: change.conflicted ? "exclamationmark.triangle.fill" : "chevron.right")
                        .font(.caption2).foregroundStyle(change.conflicted ? Color.orange : .secondary)
                }.frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).modifier(ProjectControlHover()).help(change.displayPath + "\n" + change.detail)
        }
        .padding(.horizontal, 6)
        .background(reviewChange?.path == change.path ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            if change.unstaged { Button("Stage File") { run(.stage([change])) }.disabled(!enabled) }
            if change.staged { Button("Unstage File") { run(.unstage([change])) }.disabled(!enabled) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(change.path, forType: .string)
            }
        }
    }

    private func fileName(_ change: FileChange) -> Text {
        var path = AttributedString(change.displayPath)
        if let slash = path.characters.lastIndex(of: "/") {
            path[...slash].foregroundColor = .secondary
        }
        return Text(path)
    }

    private func changeEditTime(_ change: FileChange) -> some View {
        Group {
            if let date = change.lastModified {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text(date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                }
                .help("Working file edited " + date.formatted(date: .complete, time: .complete))
                .accessibilityLabel("File edited " + date.formatted(date: .abbreviated, time: .standard))
            } else {
                Text("—").help("Edit time unavailable: the working file is deleted or inaccessible")
            }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        .frame(width: 94, alignment: .trailing)
    }

    private func changeLineCounts(_ change: FileChange) -> some View {
        Group {
            if let stats = change.lineStats {
                if stats.binary { Text("Binary").foregroundStyle(.secondary) }
                else {
                    HStack(spacing: 8) {
                        Text("+\(stats.additions ?? 0)").foregroundStyle(.green).frame(width: 40, alignment: .trailing)
                        Text("−\(stats.deletions ?? 0)").foregroundStyle(.red).frame(width: 40, alignment: .trailing)
                    }.help("Added and deleted lines compared with HEAD")
                }
            } else { Text("—").foregroundStyle(.secondary).help("Line counts unavailable for this file") }
        }
        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        .frame(width: 88, alignment: .trailing)
    }

}

private struct GitControlLabel: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}
