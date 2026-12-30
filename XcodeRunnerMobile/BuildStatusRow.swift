import SwiftUI
import UIKit

struct BuildStatusRow: View {
    let run: CompanionReply.Run
    let open: () -> Void

    private var failed: Bool { run.build?.failed == true || run.errors > 0 }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Group {
                        if failed {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        } else if run.busy {
                            ProgressView().controlSize(.small)
                        } else if run.status == "Uploaded to App Store Connect" {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if run.status == "Running" {
                            Image(systemName: "play.circle.fill").foregroundStyle(.green)
                        } else {
                            Image(systemName: "hammer.fill").foregroundStyle(.secondary)
                        }
                    }.frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(run.build?.title ?? run.status).font(.subheadline.bold()).lineLimit(1)
                            if run.errors > 0 {
                                Text("\(run.errors) \(run.errors == 1 ? "error" : "errors")")
                                    .font(.caption.weight(.medium)).foregroundStyle(.red)
                            }
                        }
                        if let issue = run.build?.issues.first {
                            Text([issue.location, issue.message].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        } else if let detail = run.build?.activity ?? run.build?.target {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let report = run.build, failed {
                CopyReportButton(text: report.text, title: "Copy for AI")
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(failed ? Color.red.opacity(0.09) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal).padding(.top, 8)
    }
}

struct BuildReportSection: View {
    let report: CompanionBuildReport

    var body: some View {
        Section {
            CopyReportButton(text: report.text, title: "Copy for AI")
            ForEach(report.issues.indices, id: \.self) { index in
                let issue = report.issues[index]
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(issue.location ?? report.title)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        CopyReportButton(text: issue.text, title: "Copy error")
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    Text(issue.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .textSelection(.enabled)
                .padding(.vertical, 4)
            }
        } header: {
            Text("Error report")
        } footer: {
            if report.omitted > 0 { Text("\(report.omitted) more errors on your Mac.") }
        }
    }
}

private struct CopyReportButton: View {
    let text: String
    let title: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = false
        }
    }
}
