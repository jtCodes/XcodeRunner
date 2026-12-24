import SwiftUI
import AppKit

/// Native text storage and noncontiguous layout avoid rebuilding a SwiftUI Text
/// for every log batch, while keeping wrapping and cross-line selection.
struct NativeConsoleTextView: NSViewRepresentable {
    let text: String
    let follow: Bool
    var accessibilityLabel = "Log output"

    private static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.headIndent = ("00:00:00.000  " as NSString).size(withAttributes: [.font: font]).width
        return style
    }()

    private static let prefix = try! NSRegularExpression(
        pattern: #"^\d\d:\d\d:\d\d\.\d{3}  (?:[^\[\r\n]{1,100}\[\d+:\d+\])?"#,
        options: .anchorsMatchLines)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 16, height: 4)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 0
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.allowsUndo = false
        textView.setAccessibilityLabel(accessibilityLabel)
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView, let storage = textView.textStorage else { return }
        let coordinator = context.coordinator
        textView.setAccessibilityLabel(accessibilityLabel)
        let changed = coordinator.previous != text
        let resumed = follow && !coordinator.followed
        coordinator.followed = follow
        guard changed || resumed else { return }
        // Measure before appending. Scrolling away only unpins the viewport,
        // so new lines still arrive and reaching the end naturally re-pins it.
        let viewport = scroll.contentView.bounds
        let atEnd = viewport.maxY >= textView.bounds.maxY - 16
        let shouldScroll = follow && (resumed || atEnd || coordinator.previous.isEmpty)
        if changed {
            let update = ConsoleTextUpdate.between(coordinator.previous, and: text)
            let selection = textView.selectedRange()
            storage.beginEditing()
            if update.removedPrefix > 0 { storage.deleteCharacters(in: NSRange(location: 0, length: update.removedPrefix)) }
            if !update.appended.isEmpty {
                let start = storage.length
                storage.append(NSAttributedString(string: update.appended, attributes: [
                    .font: Self.font,
                    .paragraphStyle: Self.paragraph,
                    .foregroundColor: NSColor.labelColor
                ]))
                // The previous batch may have ended halfway through a timestamp.
                let lineStart = (text as NSString).lineRange(for: NSRange(location: start, length: 0)).location
                let changedLines = NSRange(location: lineStart, length: storage.length - lineStart)
                Self.prefix.enumerateMatches(in: text, range: changedLines) { match, _, _ in
                    if let match { storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range) }
                }
            }
            storage.endEditing()
            // Preserve selection across appends and bounded-buffer prefix trims.
            let start = update.replacesAll ? 0 : min(storage.length, max(0, selection.location - update.removedPrefix))
            let end = update.replacesAll ? 0 : min(storage.length, max(start, NSMaxRange(selection) - update.removedPrefix))
            let adjusted = NSRange(location: start, length: end - start)
            if textView.selectedRange() != adjusted { textView.setSelectedRange(adjusted) }
            coordinator.previous = text
        }
        if shouldScroll { textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
        if resumed {
            // SwiftUI may supply the initial text before the viewport has a size.
            DispatchQueue.main.async { [weak textView, weak coordinator] in
                guard let textView, coordinator?.followed == true, let storage = textView.textStorage else { return }
                textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
            }
        }
    }

    final class Coordinator {
        var previous = ""
        var followed = false
    }
}
