import SwiftUI

struct HistoryView: View {
    let link: CompanionLink
    let project: UUID
    let commits: [CompanionReply.Commit]

    var body: some View {
        List {
            if commits.isEmpty { Text("No commits yet") }
            ForEach(commits) { commit in
                NavigationLink {
                    PatchView(link: link, project: project, commit: commit)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(commit.subject).font(.headline).lineLimit(2)
                        Text(commit.author).font(.subheadline)
                        HStack {
                            Text(commit.date, style: .relative)
                            Spacer()
                            Text(commit.id.prefix(8)).monospaced()
                        }.font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
        .listStyle(.plain)
    }
}

struct PatchView: View {
    let link: CompanionLink
    let project: UUID
    var file: CompanionReply.File?
    var commit: CompanionReply.Commit?
    @State private var scope = CompanionRequest.Scope.all
    @State private var review = ReviewState()

    private var target: ReviewTarget {
        if let file { return .file(project, file.path, scope) }
        return .commit(project, commit?.id ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let file {
                Text(file.displayPath).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).padding(.horizontal)
                Picker("Changes", selection: $scope) {
                    ForEach(CompanionRequest.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding()
            }
            if let lines = review.lines {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(lines.indices, id: \.self) { i in
                            let line = lines[i]
                            Text(verbatim: line.isEmpty ? " " : String(line))
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(.horizontal, 12).padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(tint(line))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ReviewUpdates(state: review, link: link, target: target))
        .navigationTitle(file.map { ($0.path as NSString).lastPathComponent } ?? String(commit?.id.prefix(8) ?? "Commit"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tint(_ line: Substring) -> Color {
        if line.hasPrefix("@@") { return .blue.opacity(0.12) }
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green.opacity(0.15) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red.opacity(0.15) }
        return .clear
    }
}
