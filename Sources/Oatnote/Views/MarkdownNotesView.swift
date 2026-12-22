import AppKit
import OatnoteCore
import SwiftUI

/// Borderless, auto-growing Markdown notes editor with live inline typography styling
/// (headings, bold, italic, inline code, blockquotes, lists, checklists) and an optional
/// clean rendered Preview mode with clickable checkboxes. Zero inner scrollbars.
struct MarkdownNotesView: View {
    @Binding var text: String
    var placeholder: String = "Write notes..."
    var minHeight: CGFloat = 120
    var showHeader: Bool = true
    var showModeToggle: Bool = true
    var isSavingIndicator: String? = nil
    var externalPreviewBinding: Binding<Bool>? = nil
    /// Search text to highlight in the notes (display only, never saved).
    var highlightQuery: String = ""

    @State private var localIsPreview = false

    private var isPreview: Bool {
        externalPreviewBinding?.wrappedValue ?? localIsPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showHeader {
                HStack(alignment: .center, spacing: 10) {
                    Text("Notes")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ZDS.textMuted)

                    if let status = isSavingIndicator {
                        Text(status)
                            .font(.system(size: 11))
                            .foregroundStyle(ZDS.textDisabled)
                            .transition(.opacity)
                    }

                    Spacer()

                    if showModeToggle && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Picker("", selection: externalPreviewBinding ?? $localIsPreview) {
                            Text("Write").tag(false)
                            Text("Preview").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 124)
                    }
                }
            }

            if isPreview {
                MarkdownRenderedPreview(text: $text, highlightQuery: highlightQuery)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            } else {
                GrowingMarkdownEditor(
                    text: $text,
                    placeholder: placeholder,
                    minHeight: minHeight,
                    highlightQuery: highlightQuery
                )
            }
        }
    }
}

// MARK: - Live-Styled Auto-Growing AppKit Markdown Editor

private struct GrowingMarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let minHeight: CGFloat
    var highlightQuery: String = ""

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> MarkdownEditorContainerView {
        let container = MarkdownEditorContainerView(placeholder: placeholder)
        container.textView.delegate = context.coordinator
        container.textView.searchQuery = highlightQuery
        container.setText(text)
        return container
    }

    func updateNSView(_ nsView: MarkdownEditorContainerView, context: Context) {
        context.coordinator.parent = self
        if nsView.textView.searchQuery != highlightQuery {
            nsView.textView.searchQuery = highlightQuery
            nsView.textView.applyMarkdownHighlighting()
        }
        if nsView.textView.string != text {
            nsView.setText(text)
        }
        nsView.placeholder = placeholder
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownEditorContainerView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.bounds.width
        guard width > 0 else { return nil }
        let measured = nsView.measuredHeight(forWidth: width)
        return CGSize(width: width, height: max(measured, minHeight))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GrowingMarkdownEditor

        init(_ parent: GrowingMarkdownEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? MarkdownTextView else { return }
            let updated = textView.string
            textView.applyMarkdownHighlighting()
            if parent.text != updated {
                parent.text = updated
            }
            textView.enclosingContainer?.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let mdView = textView as? MarkdownTextView else { return false }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                return mdView.handleSmartNewline()
            }
            return false
        }
    }
}

final class MarkdownEditorContainerView: NSView {
    let textView: MarkdownTextView
    private let placeholderField: NSTextField

    var placeholder: String {
        didSet { placeholderField.stringValue = placeholder }
    }

    init(placeholder: String) {
        self.placeholder = placeholder
        self.textView = MarkdownTextView(frame: .zero)
        self.placeholderField = NSTextField(labelWithString: placeholder)
        super.init(frame: .zero)

        textView.enclosingContainer = self
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.typingAttributes = MarkdownHighlighter.baseAttributes()

        placeholderField.font = MarkdownHighlighter.bodyFont
        placeholderField.textColor = .placeholderTextColor
        placeholderField.lineBreakMode = .byWordWrapping
        placeholderField.maximumNumberOfLines = 2
        placeholderField.isEditable = false
        placeholderField.isSelectable = false
        placeholderField.drawsBackground = false
        placeholderField.isBordered = false

        addSubview(placeholderField)
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setText(_ newText: String) {
        let savedRanges = textView.selectedRanges
        textView.string = newText
        textView.applyMarkdownHighlighting()
        if !savedRanges.isEmpty,
           let first = savedRanges.first?.rangeValue,
           first.location + first.length <= (newText as NSString).length {
            textView.selectedRanges = savedRanges
        }
        placeholderField.isHidden = !newText.isEmpty
        invalidateIntrinsicContentSize()
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        textView.frame = bounds
        if let container = textView.textContainer {
            container.containerSize = NSSize(width: max(bounds.width, 1), height: .greatestFiniteMagnitude)
        }
        placeholderField.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 24)
        placeholderField.isHidden = !textView.string.isEmpty
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return 120
        }
        textContainer.containerSize = NSSize(width: max(width, 1), height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // Add a comfortable breathing room line below the last line of text.
        return ceil(used.height) + 28
    }
}

final class MarkdownTextView: NSTextView {
    weak var enclosingContainer: MarkdownEditorContainerView?
    /// Search matches are painted as a background attribute after Markdown styling; the string is untouched.
    var searchQuery: String = ""

    override func didChangeText() {
        super.didChangeText()
        enclosingContainer?.layoutSubtreeIfNeeded()
    }

    func applyMarkdownHighlighting() {
        guard let storage = textStorage else { return }
        let savedSelection = selectedRanges
        MarkdownHighlighter.highlight(storage)
        if !searchQuery.isEmpty {
            let text = storage.string
            storage.beginEditing()
            for match in TextSearch.ranges(of: searchQuery, in: text) {
                storage.addAttribute(.backgroundColor, value: ZDS.searchMatchNS, range: NSRange(match, in: text))
            }
            storage.endEditing()
        }
        selectedRanges = savedSelection
        typingAttributes = MarkdownHighlighter.baseAttributes()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "b":
                wrapSelection(with: "**")
                return true
            case "i":
                wrapSelection(with: "*")
                return true
            case "e":
                wrapSelection(with: "`")
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func wrapSelection(with marker: String) {
        let range = selectedRange()
        let current = (string as NSString).substring(with: range)
        let replacement = "\(marker)\(current)\(marker)"
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            let cursorOffset = range.location + marker.count + (current as NSString).length
            setSelectedRange(NSRange(location: cursorOffset, length: 0))
        }
    }

    /// Continues Markdown lists and checklists automatically on Enter, and exits empty list items.
    func handleSmartNewline() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let nsText = string as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: sel.location, length: 0))
        let line = nsText.substring(with: lineRange).replacingOccurrences(of: "\n", with: "")

        let patterns: [(regex: String, nextPrefix: (NSTextCheckingResult, NSString) -> String)] = [
            (#"^(\s*)- \[[ xX]\] (.*)$"#, { match, s in "\(s.substring(with: match.range(at: 1)))- [ ] " }),
            (#"^(\s*)([-*]) (.*)$"#, { match, s in "\(s.substring(with: match.range(at: 1)))\(s.substring(with: match.range(at: 2))) " }),
            (#"^(\s*)(\d+)\. (.*)$"#, { match, s in
                let indent = s.substring(with: match.range(at: 1))
                let num = (Int(s.substring(with: match.range(at: 2))) ?? 1) + 1
                return "\(indent)\(num). "
            })
        ]

        let nsLine = line as NSString
        let fullLine = NSRange(location: 0, length: nsLine.length)

        for entry in patterns {
            guard let regex = try? NSRegularExpression(pattern: entry.regex),
                  let match = regex.firstMatch(in: line, range: fullLine) else { continue }
            let content = nsLine.substring(with: match.range(at: match.numberOfRanges - 1))
                .trimmingCharacters(in: .whitespaces)
            if content.isEmpty {
                // Exit list when pressing Enter on an empty bullet item.
                let replaceRange = NSRange(location: lineRange.location, length: nsLine.length)
                if shouldChangeText(in: replaceRange, replacementString: "") {
                    replaceCharacters(in: replaceRange, with: "")
                    didChangeText()
                }
                return true
            } else {
                let prefix = entry.nextPrefix(match, nsLine)
                let insertion = "\n\(prefix)"
                if shouldChangeText(in: sel, replacementString: insertion) {
                    replaceCharacters(in: sel, with: insertion)
                    didChangeText()
                }
                return true
            }
        }
        return false
    }
}

// MARK: - Live Markdown Syntax & Typography Highlighter

@MainActor
private enum MarkdownHighlighter {
    static let bodyFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let boldFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let italicFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    static func baseParagraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 4
        return style
    }

    static func baseAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: baseParagraphStyle()
        ]
    }

    static func highlight(_ storage: NSTextStorage) {
        let fullText = storage.string
        let nsText = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else { return }

        storage.beginEditing()
        defer { storage.endEditing() }

        storage.setAttributes(baseAttributes(), range: fullRange)

        // Block-level line styling
        nsText.enumerateSubstrings(in: fullRange, options: .byLines) { lineOpt, lineRange, _, _ in
            guard let line = lineOpt else { return }
            if line.hasPrefix("### ") {
                applyHeading(storage: storage, lineRange: lineRange, hashCount: 3, size: 15.5)
            } else if line.hasPrefix("## ") {
                applyHeading(storage: storage, lineRange: lineRange, hashCount: 2, size: 17)
            } else if line.hasPrefix("# ") {
                applyHeading(storage: storage, lineRange: lineRange, hashCount: 1, size: 19.5)
            } else if line.hasPrefix("> ") {
                let quoteStyle = NSMutableParagraphStyle()
                quoteStyle.lineSpacing = 5
                quoteStyle.headIndent = 14
                quoteStyle.firstLineHeadIndent = 14
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: quoteStyle
                ], range: lineRange)
                storage.addAttribute(
                    .foregroundColor,
                    value: NSColor.tertiaryLabelColor,
                    range: NSRange(location: lineRange.location, length: min(2, lineRange.length))
                )
            } else if let bulletMatch = firstMatch(#"^(\s*(?:- \[[ xX]\]|[-*]|\d+\.)\s)"#, in: line) {
                let markerRange = NSRange(location: lineRange.location, length: bulletMatch.length)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: markerRange)
                if line.contains("- [x] ") || line.contains("- [X] ") {
                    let bodyRange = NSRange(
                        location: lineRange.location + bulletMatch.length,
                        length: max(0, lineRange.length - bulletMatch.length)
                    )
                    storage.addAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .foregroundColor: NSColor.secondaryLabelColor
                    ], range: bodyRange)
                }
            }
        }

        // Inline **bold**
        applyInline(pattern: #"(\*\*)(.+?)(\*\*)"#, in: fullText, storage: storage) { match in
            storage.addAttribute(.font, value: boldFont, range: match.range(at: 2))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 1))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 3))
        }

        // Inline *italic* (avoiding **)
        applyInline(pattern: #"(?<!\*)(\*)([^\*\n]+?)(\*)(?!\*)"#, in: fullText, storage: storage) { match in
            storage.addAttribute(.font, value: italicFont, range: match.range(at: 2))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 1))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 3))
        }

        // Inline `code`
        applyInline(pattern: #"(`)([^`\n]+?)(`)"#, in: fullText, storage: storage) { match in
            storage.addAttributes([
                .font: codeFont,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.35)
            ], range: match.range)
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 1))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 3))
        }
    }

    private static func applyHeading(storage: NSTextStorage, lineRange: NSRange, hashCount: Int, size: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacingBefore = 8
        style.paragraphSpacing = 4
        storage.addAttributes([
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .paragraphStyle: style
        ], range: lineRange)
        let prefixLen = min(hashCount + 1, lineRange.length)
        storage.addAttribute(
            .foregroundColor,
            value: NSColor.tertiaryLabelColor,
            range: NSRange(location: lineRange.location, length: prefixLen)
        )
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSRange? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))?.range
    }

    private static func applyInline(
        pattern: String,
        in text: String,
        storage: NSTextStorage,
        handler: (NSTextCheckingResult) -> Void
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            handler(match)
        }
    }
}

// MARK: - Rendered Markdown Preview (with Interactive Checkboxes)

private struct MarkdownRenderedPreview: View {
    @Binding var text: String
    var highlightQuery: String = ""

    private var lines: [String] {
        text.components(separatedBy: .newlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                renderedLine(line, index: index)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func renderedLine(_ line: String, index: Int) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 4)
        } else if trimmed.hasPrefix("### ") {
            inlineMarkdown(String(trimmed.dropFirst(4)))
                .font(.system(size: 15.5, weight: .bold))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("## ") {
            inlineMarkdown(String(trimmed.dropFirst(3)))
                .font(.system(size: 17, weight: .bold))
                .padding(.top, 8)
        } else if trimmed.hasPrefix("# ") {
            inlineMarkdown(String(trimmed.dropFirst(2)))
                .font(.system(size: 20, weight: .bold))
                .padding(.top, 10)
        } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            let checked = !trimmed.hasPrefix("- [ ] ")
            Button {
                toggleCheckbox(at: index)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13))
                        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    inlineMarkdown(String(trimmed.dropFirst(6)))
                        .font(.system(size: 14))
                        .strikethrough(checked)
                        .foregroundStyle(checked ? .secondary : .primary)
                }
            }
            .buttonStyle(.plain)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("–")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(.system(size: 14))
                    .lineSpacing(4)
            }
        } else if trimmed.hasPrefix("> ") {
            inlineMarkdown(String(trimmed.dropFirst(2)))
                .font(.system(size: 14))
                .italic()
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .padding(.vertical, 2)
        } else {
            inlineMarkdown(line)
                .font(.system(size: 14))
                .lineSpacing(4)
        }
    }

    private func inlineMarkdown(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            var styled = attributed
            styled.highlightSearchMatches(of: highlightQuery)
            return Text(styled)
        }
        return Text(AttributedString.highlighting(raw, query: highlightQuery))
    }

    private func toggleCheckbox(at lineIndex: Int) {
        var mutable = lines
        guard lineIndex < mutable.count else { return }
        let line = mutable[lineIndex]
        if let range = line.range(of: "- [ ] ") {
            mutable[lineIndex].replaceSubrange(range, with: "- [x] ")
        } else if let range = line.range(of: "- [x] ") {
            mutable[lineIndex].replaceSubrange(range, with: "- [ ] ")
        } else if let range = line.range(of: "- [X] ") {
            mutable[lineIndex].replaceSubrange(range, with: "- [ ] ")
        }
        text = mutable.joined(separator: "\n")
    }
}
