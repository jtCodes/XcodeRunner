import SwiftUI

struct GitHistoryView: View {
    let snapshot: GitChanges.Snapshot
    @State private var commits: [GitCommit] = []
    @State private var limit = 40
    @State private var error: String?
    @State private var selected: GitCommit?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            if let error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled)
            } else if snapshot.head == nil {
                Text("No commits yet").foregroundStyle(.secondary)
            } else if commits.isEmpty {
                ProgressView().controlSize(.small)
            }
            ForEach(commits) { commit in
                Button { selected = commit } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(commit.subject).font(.callout.weight(.medium))
                        HStack {
                            Text(commit.author).truncationMode(.tail)
                            Text(commit.date, style: .relative)
                            Spacer()
                            Text(commit.id.prefix(8)).monospaced()
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).padding(7).contentShape(Rectangle())
                }
                .buttonStyle(.plain).modifier(ProjectControlHover())
                .contextMenu {
                    Button("Copy Commit ID") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commit.id, forType: .string)
                    }
                }
            }
            if commits.count == limit {
                Button("Load More") { limit += 40 }.padding(.top, 8)
            }
        }
        .task(id: "\(snapshot.head ?? "")|\(limit)") {
            do {
                let result = try await GitRepository(snapshot: snapshot).history(limit: limit)
                guard !Task.isCancelled else { return }
                commits = result; error = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .sheet(item: $selected) { commit in
            GitCommitReview(repository: GitRepository(snapshot: snapshot), commit: commit)
        }
    }
}

private struct GitCommitReview: View {
    let repository: GitRepository
    let commit: GitCommit
    @Environment(\.dismiss) private var dismiss
    @State private var document: GitDiffDocument?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(commit.subject).font(.headline).lineLimit(1)
                    Text("\(commit.author) · \(commit.date.formatted()) · \(commit.id.prefix(8))")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let document {
                NativeDiffTextView(document: document, identity: commit.id, swift: false)
            } else if let error {
                Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
            } else { ProgressView(); Spacer() }
        }
        .padding(16).frame(width: 800, height: 520)
        .task { do { document = try await repository.patch(for: commit) } catch { self.error = error.localizedDescription } }
    }
}
