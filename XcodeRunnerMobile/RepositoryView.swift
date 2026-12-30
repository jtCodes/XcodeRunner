import SwiftUI

struct RepositoryView: View {
    typealias Status = CompanionReply.Status
    let link: CompanionLink
    let project: CompanionReply.Project
    @Environment(\.scenePhase) private var phase
    @State private var review = ReviewState()
    private var status: Status? { review.reply?.status }
    private var target: ReviewTarget { .repository(project.id, history: history) }
    @State private var history = false
    @State private var filter = ""
    @State private var error: String?
    @State private var busy = false
    @State private var showingCommit = false
    @State private var discardReview: DiscardReview?
    @State private var showingRun = false
    @State private var run: CompanionReply.Run?
    @State private var showingPermissions = false
    @State private var summary = ""
    @State private var details = ""
    @State private var destination: String?
    @State private var pushing = false

    var body: some View {
        VStack(spacing: 0) {
            if let run, run.build != nil || run.busy {
                BuildStatusRow(run: run) { showingRun = true }
            }
            if let status {
                controls(status)
                Picker("Review", selection: $history) {
                    Text("Changes (\(status.files.count))").tag(false)
                    Text("History").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 10)
                if let error { failure(error) }
                if history {
                    HistoryView(link: link, project: project.id, commits: review.reply?.history ?? [])
                } else {
                    changes(status)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ReviewUpdates(state: review, link: link, target: target,
                                paused: busy || showingCommit || showingRun || pushing || destination != nil || discardReview != nil))
        .navigationTitle(project.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            DeviceRunView(link: link, project: project, showingPanel: $showingRun, run: $run)
                .disabled(busy)
            if busy { ProgressView() }
            else {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await review.update(target, visit: true) { try await link.request($0) } }
                }
            }
        }
        .onChange(of: phase) { _, phase in
            // Don't carry confirmations for an old checkout across a background visit.
            if phase == .background && !busy {
                showingCommit = false
                discardReview = nil
                destination = nil
                pushing = false
            }
        }
        .sheet(isPresented: $showingCommit) {
            if let status { composer(status) }
        }
        .alert(discardReview?.title ?? "", isPresented: Binding(
            get: { discardReview != nil }, set: { if !$0 { discardReview = nil } }
        ), presenting: discardReview) { selection in
            Button("Cancel", role: .cancel) {}
            if !selection.tracked.isEmpty, selection.tracked.count < selection.indices.count {
                Button("Discard Tracked Only (\(selection.tracked.count))", role: .destructive) {
                    perform(.discard(indices: selection.tracked), selection.status)
                }
            }
            Button(selection.actionTitle, role: selection.restoring ? nil : .destructive) {
                perform(.discard(indices: selection.indices), selection.status)
            }
        } message: { selection in Text(selection.message) }
        .alert("Allow Git changes on your Mac", isPresented: $showingPermissions) {
            Button("OK") {}
        } message: {
            Text("In XcodeRunner, open File → iOS Companion and turn on Allow Git changes. Your iPhone will refresh automatically.")
        }
        .confirmationDialog("Switch to \(destination ?? "")?",
                            isPresented: .init(get: { destination != nil }, set: { if !$0 { destination = nil } }),
                            titleVisibility: .visible, presenting: destination) { name in
            if let status {
                Button("Switch if clean") { perform(.switchBranch(name, .clean), status) }
                Button("Bring local changes") { perform(.switchBranch(name, .carry), status) }
                if !status.detached {
                    Button("Stash on \(status.project.branch) and switch") { perform(.switchBranch(name, .stash), status) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This changes the whole checkout on your Mac. Stashing saves tracked and untracked edits for restoration on this branch.")
        }
        .alert("Push to \(status?.pushTarget ?? "")?", isPresented: $pushing) {
            Button("Cancel", role: .cancel) {}
            Button("Push") {
                if let status, let target = status.pushTarget { perform(.push(target), status) }
            }
        } message: { Text("Send committed changes from \(status?.project.branch ?? "") using your Mac’s Git account.") }
    }

    private func controls(_ status: Status) -> some View {
        HStack(spacing: 14) {
            Menu {
                Section("Local branches") {
                    ForEach(status.branches, id: \.self) { branch in
                        Button(branch) { destination = branch }.disabled(branch == status.project.branch)
                    }
                }
                if status.files.isEmpty, let stash = status.stash {
                    Button("Restore stash") { perform(.restore(stash), status) }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(status.project.branch).font(.headline).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption)
                }
            }.disabled(!status.writable || busy)
            Spacer(minLength: 0)
            if !status.writable {
                Label("Git read-only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            } else if let remote = status.remote {
                Menu {
                    Button("Fetch \(remote)", systemImage: "arrow.clockwise") { perform(.fetch(remote), status) }
                    if let target = status.upstream {
                        Button("Pull from \(target)", systemImage: "arrow.down") { perform(.pull(target), status) }
                            .disabled(status.behind == 0 || status.ahead > 0 || !status.files.isEmpty)
                    }
                    if let target = status.pushTarget {
                        Button(status.upstream == nil ? "Publish to \(target)" : "Push to \(target)", systemImage: "arrow.up") {
                            pushing = true
                        }.disabled(status.behind > 0 || (status.upstream != nil && status.ahead == 0))
                    }
                } label: {
                    Label(status.ahead + status.behind == 0 ? "Sync" : "↑\(status.ahead)  ↓\(status.behind)",
                          systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium)).fixedSize()
                }.disabled(busy)
            }
        }.padding()
    }

    private func changes(_ status: Status) -> some View {
        let staged = status.files.filter(\.staged).count
        let visible = status.visibleIndices(matching: filter)
        let files = visible.map { (index: $0, file: status.files[$0]) }
        return List {
            if !status.files.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter files", text: $filter).autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !filter.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { filter = "" }.labelStyle(.iconOnly)
                    }
                }
                selectionBar(status, indices: visible)
            }
            if status.files.contains(where: \.conflict) {
                Text("Resolve conflicts on the Mac before committing.").foregroundStyle(.orange)
            } else if status.detached {
                Text("Switch to a branch before committing.").foregroundStyle(.orange)
            }
            if status.ahead > 0 && status.behind > 0 {
                Text("The branches have diverged. Merge or rebase on the Mac.").foregroundStyle(.orange)
            }
            ForEach(files, id: \.file.id) { row in
                let file = row.file
                HStack(spacing: 8) {
                    if status.writable {
                        stageButton(file, status)
                    }
                    NavigationLink {
                        PatchView(link: link, project: project.id, file: file)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text((file.path as NSString).lastPathComponent).font(.body.weight(.medium))
                            Text(file.displayPath).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Text(file.kind).foregroundStyle(.secondary)
                                if file.staged { Text(file.unstaged ? "Partial" : "Staged").foregroundStyle(.tint) }
                                Spacer()
                                if let plus = file.additions, let minus = file.deletions {
                                    Text("+\(plus)").foregroundStyle(.green)
                                    Text("−\(minus)").foregroundStyle(.red)
                                }
                            }.font(.caption.monospacedDigit())
                        }.lineLimit(1).truncationMode(.middle).padding(.vertical, 4)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    discardButton(status, indices: [row.index])
                }
                .contextMenu { discardButton(status, indices: [row.index]) }
            }
            if visible.isEmpty && !status.files.isEmpty { Text("No matching files").foregroundStyle(.secondary) }
        }
        .listStyle(.plain)
        .overlay {
            if status.files.isEmpty { ContentUnavailableView("Working tree clean", systemImage: "checkmark.circle") }
        }
        .safeAreaInset(edge: .bottom) {
            if !status.files.isEmpty {
                Button {
                    if status.writable { error = nil; showingCommit = true }
                    else { showingPermissions = true }
                } label: {
                    Label(staged == 0 ? "Commit" : "Commit \(staged) \(staged == 1 ? "file" : "files")",
                          systemImage: status.writable ? "checkmark.circle" : "lock").font(.headline)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(busy || (status.writable && (status.detached || status.files.contains(where: \.conflict))))
                .padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder
    private func selectionBar(_ status: Status, indices: [Int]) -> some View {
        if let action = status.selectionAction(for: indices), case .setStaged(let select, _) = action {
            HStack {
                Text("\(indices.filter { status.files[$0].staged }.count) of \(indices.count) staged")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(select ? "Select All" : "Deselect All") { perform(action, status) }
                    .buttonStyle(.borderless).disabled(busy)
                discardButton(status, indices: indices)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private func discardButton(_ status: Status, indices: [Int]) -> some View {
        if !showingCommit, let selection = DiscardReview(status, visible: indices) {
            Button(role: selection.restoring ? nil : .destructive) {
                discardReview = selection
            } label: {
                Label(selection.restoring ? "Restore File" : "Discard Changes…",
                      systemImage: "arrow.uturn.backward")
            }
            .disabled(busy)
        }
    }

    private func stageButton(_ file: CompanionReply.File, _ status: Status) -> some View {
        Button {
            perform(file.staged ? .unstage(file.path) : .stage(file.path), status)
        } label: {
            Image(systemName: file.staged ? (file.unstaged ? "minus.circle.fill" : "checkmark.circle.fill") : "circle")
                .font(.title2).foregroundStyle(file.staged ? Color.accentColor : .secondary)
                .frame(width: 36, height: 44)
        }.buttonStyle(.borderless).disabled(busy || file.conflict)
            .accessibilityLabel(file.staged ? "Unstage \(file.path)" : "Stage \(file.path)")
    }

    private func composer(_ status: Status) -> some View {
        NavigationStack {
            Form {
                if let error { failure(error) }
                Section("Commit to \(status.project.branch)") {
                    TextField("Summary", text: $summary)
                    TextField("Description (optional)", text: $details, axis: .vertical).lineLimit(2...5)
                }
                Section("All project changes") {
                    selectionBar(status, indices: Array(status.files.indices))
                    ForEach(status.files) { file in
                        HStack {
                            stageButton(file, status)
                            Text(file.displayPath).font(.callout).lineLimit(2).truncationMode(.middle)
                            if file.staged && file.unstaged { Text("Partial").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("Commit").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingCommit = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Commit") { perform(.commit(summary, details), status) }
                        .disabled(busy || !status.writable || status.detached || status.files.contains(where: \.conflict)
                                  || summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !status.files.contains(where: \.staged))
                }
            }
            .disabled(busy).interactiveDismissDisabled(busy)
        }
    }

    private func failure(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.red).padding(.horizontal)
    }

    private func perform(_ action: CompanionRequest.Action, _ reviewed: Status) {
        guard !busy else { return }
        busy = true
        review.invalidate()
        error = nil
        Task {
            defer { busy = false }
            do {
                _ = try await link.load(action, project: project.id, revision: reviewed.revision)
                if case .commit = action {
                    summary = ""; details = ""; showingCommit = false
                } else if showingCommit {
                    // The normal review loop is paused while the commit sheet is open.
                    await review.update(target, visit: true) { try await link.request($0) }
                    if review.error != nil || status?.writable != true || status?.project.branch != reviewed.project.branch {
                        showingCommit = false
                    }
                }
            } catch {
                showingCommit = false
                self.error = error.localizedDescription
            }
        }
    }
}
