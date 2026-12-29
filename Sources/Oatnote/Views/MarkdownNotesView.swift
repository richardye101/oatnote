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
    /// Folder that note image links (`attachments/...`) are relative to.
    var imageBaseURL: URL? = nil
    /// Stores a pasted PNG and returns its relative path. When nil, pasting behaves as plain text.
    var onPasteImage: ((Data) -> String?)? = nil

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
                MarkdownRenderedPreview(text: $text, highlightQuery: highlightQuery, imageBaseURL: imageBaseURL)
                    .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            } else {
                GrowingMarkdownEditor(
                    text: $text,
                    placeholder: placeholder,
                    minHeight: minHeight,
                    highlightQuery: highlightQuery,
                    imageBaseURL: imageBaseURL,
                    onPasteImage: onPasteImage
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
    var imageBaseURL: URL? = nil
    var onPasteImage: ((Data) -> String?)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> MarkdownEditorContainerView {
        let container = MarkdownEditorContainerView(placeholder: placeholder)
        container.textView.delegate = context.coordinator
        container.textView.searchQuery = highlightQuery
        container.textView.imageBaseURL = imageBaseURL
        container.textView.onPasteImage = onPasteImage
        container.setText(text)
        return container
    }

    func updateNSView(_ nsView: MarkdownEditorContainerView, context: Context) {
        context.coordinator.parent = self
        if nsView.textView.searchQuery != highlightQuery {
            nsView.textView.searchQuery = highlightQuery
            nsView.textView.applyMarkdownHighlighting()
        }
        nsView.textView.imageBaseURL = imageBaseURL
        nsView.textView.onPasteImage = onPasteImage
        if nsView.textView.markdownString() != text {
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
            let updated = textView.markdownString()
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
        textView.loadMarkdown(newText)
        textView.applyMarkdownHighlighting()
        textView.resizeAttachments(toWidth: bounds.width)
        if !savedRanges.isEmpty,
           let first = savedRanges.first?.rangeValue,
           first.location + first.length <= (textView.textStorage?.length ?? 0) {
            textView.selectedRanges = savedRanges
        }
        placeholderField.isHidden = (textView.textStorage?.length ?? 0) > 0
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
        placeholderField.isHidden = (textView.textStorage?.length ?? 0) > 0
        textView.resizeAttachments(toWidth: bounds.width)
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

/// An inline image in the notes editor. Saved as `markdown` (`![](attachments/...)`).
final class NoteImageAttachment: NSTextAttachment {
    let markdown: String
    let loadedImage: NSImage

    init(markdown: String, image: NSImage) {
        self.markdown = markdown
        self.loadedImage = image
        super.init(data: nil, ofType: nil)
        self.image = image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Fits the image in `width` and 360 pt of height, keeping its aspect ratio and never enlarging it.
    func fit(toWidth width: CGFloat) {
        let size = loadedImage.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(1, max(width, 1) / size.width, 360 / size.height)
        bounds = CGRect(x: 0, y: 0, width: floor(size.width * scale), height: floor(size.height * scale))
    }
}

final class MarkdownTextView: NSTextView {
    weak var enclosingContainer: MarkdownEditorContainerView?
    var imageBaseURL: URL?
    var onPasteImage: ((Data) -> String?)?
    private var attachmentWidth: CGFloat = 0
    /// Search matches are painted as a background attribute after Markdown styling; the string is untouched.
    var searchQuery: String = ""

    override func didChangeText() {
        super.didChangeText()
        enclosingContainer?.layoutSubtreeIfNeeded()
    }

    /// Replaces the contents with `text`, turning each image link whose file loads into an inline attachment.
    func loadMarkdown(_ text: String) {
        textStorage?.setAttributedString(attributedMarkdown(text))
    }

    /// Builds attributed text from Markdown, turning each image link whose file loads into an attachment.
    private func attributedMarkdown(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let nsText = text as NSString
        var cursor = 0
        if let base = imageBaseURL {
            for link in NoteImageLinks.matches(in: text) {
                guard let image = NoteImageCache.image(at: base.appendingPathComponent(link.path)) else { continue }
                result.append(NSAttributedString(string: nsText.substring(with: NSRange(location: cursor, length: link.range.location - cursor))))
                result.append(attachmentString(markdown: link.markdown, image: image))
                cursor = link.range.location + link.range.length
            }
        }
        result.append(NSAttributedString(string: nsText.substring(from: cursor)))
        return result
    }

    private func attachmentString(markdown: String, image: NSImage) -> NSAttributedString {
        let attachment = NoteImageAttachment(markdown: markdown, image: image)
        attachment.fit(toWidth: attachmentWidth > 0 ? attachmentWidth : 10_000)
        return NSAttributedString(attachment: attachment)
    }

    /// The Markdown text, with each inline image turned back into its `![](path)` link.
    func markdownString() -> String {
        guard let storage = textStorage else { return string }
        return markdownString(in: NSRange(location: 0, length: storage.length))
    }

    private func markdownString(in target: NSRange) -> String {
        guard let storage = textStorage else { return string }
        var output = ""
        let nsString = storage.string as NSString
        var cursor = target.location
        storage.enumerateAttribute(.attachment, in: target) { value, range, _ in
            guard let attachment = value as? NoteImageAttachment else { return }
            output += nsString.substring(with: NSRange(location: cursor, length: range.location - cursor))
            output += attachment.markdown
            cursor = range.location + range.length
        }
        output += nsString.substring(with: NSRange(location: cursor, length: target.location + target.length - cursor))
        return output
    }

    /// Copy and cut write Markdown, so inline images survive as `![](path)` links instead of U+FFFC.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard range.length > 0, textStorage != nil else { return super.writeSelection(to: pboard, types: types) }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(markdownString(in: range), forType: .string)
    }

    /// Pastes plain text, restoring any image links whose files exist as inline images.
    private func pasteText(_ sender: Any?) {
        guard imageBaseURL != nil,
              let text = NSPasteboard.general.string(forType: .string),
              !NoteImageLinks.matches(in: text).isEmpty else { return super.paste(sender) }
        let attributed = attributedMarkdown(text)
        guard attributed.string != text else { return super.paste(sender) }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: attributed.string) else { return }
        textStorage?.replaceCharacters(in: range, with: attributed)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + attributed.length, length: 0))
    }

    func resizeAttachments(toWidth width: CGFloat) {
        guard let storage = textStorage, width > 0, abs(width - attachmentWidth) > 0.5 else { return }
        attachmentWidth = width
        var changed = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let attachment = value as? NoteImageAttachment {
                attachment.fit(toWidth: width)
                changed = true
            }
        }
        if changed {
            layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
            enclosingContainer?.invalidateIntrinsicContentSize()
        }
    }

    /// A plain-text view only lists text types, so AppKit disables Paste (and Cmd+V just beeps)
    /// when the clipboard holds nothing but an image, such as a screenshot. Listing image types
    /// keeps Paste enabled so `paste(_:)` below can handle them.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let base = super.readablePasteboardTypes
        guard onPasteImage != nil else { return base }
        return base + [.png, .tiff].filter { !base.contains($0) }
    }

    override func paste(_ sender: Any?) {
        guard onPasteImage != nil else { return super.paste(sender) }
        let pasteboard = NSPasteboard.general
        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let types = (pasteboard.types ?? []).map(\.rawValue)
        var pngs: [Data] = []
        switch NotePasteboard.classify(typeIdentifiers: types, fileURLs: fileURLs, plainText: pasteboard.string(forType: .string)) {
        case .text:
            return pasteText(sender)
        case .imageData:
            if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
               let png = Self.pngData(from: data) {
                pngs.append(png)
            }
        case .imageFiles(let urls):
            for url in urls {
                if let data = try? Data(contentsOf: url), let png = Self.pngData(from: data) { pngs.append(png) }
            }
        }
        guard !pngs.isEmpty else { return super.paste(sender) }
        insertImages(pngs)
    }

    private static func pngData(from data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    private func insertImages(_ pngs: [Data]) {
        guard let storage = textStorage, let base = imageBaseURL, let save = onPasteImage else { return }
        let range = selectedRange()
        let nsText = storage.string as NSString
        let insertion = NSMutableAttributedString()
        let baseAttrs = MarkdownHighlighter.baseAttributes()
        var added = 0
        for png in pngs {
            guard let path = save(png), let image = NSImage(contentsOf: base.appendingPathComponent(path)) else { continue }
            let atLineStart = added > 0 ? true : (range.location == 0 || nsText.character(at: range.location - 1) == 10)
            if !atLineStart { insertion.append(NSAttributedString(string: "\n", attributes: baseAttrs)) }
            insertion.append(attachmentString(markdown: "![](\(path))", image: image))
            insertion.append(NSAttributedString(string: "\n", attributes: baseAttrs))
            added += 1
        }
        guard added > 0 else { return }
        // The last image already ends with a newline; drop it if the text after the selection starts with one.
        let after = range.location + range.length
        if after < nsText.length, nsText.character(at: after) == 10 {
            insertion.deleteCharacters(in: NSRange(location: insertion.length - 1, length: 1))
        }
        guard shouldChangeText(in: range, replacementString: insertion.string) else { return }
        storage.replaceCharacters(in: range, with: insertion)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + insertion.length, length: 0))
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
        guard let storage = textStorage else { return }
        // Build the replacement attributed so inline image attachments in the selection survive.
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let markerString = NSAttributedString(string: marker, attributes: typingAttributes)
        replacement.insert(markerString, at: 0)
        replacement.append(markerString)
        if shouldChangeText(in: range, replacementString: replacement.string) {
            storage.replaceCharacters(in: range, with: replacement)
            didChangeText()
            let cursorOffset = range.location + (marker as NSString).length + range.length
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

        var attachments: [(NSRange, Any)] = []
        storage.enumerateAttribute(.attachment, in: fullRange) { value, range, _ in
            if let value { attachments.append((range, value)) }
        }
        storage.setAttributes(baseAttributes(), range: fullRange)
        for (range, value) in attachments {
            storage.addAttribute(.attachment, value: value, range: range)
        }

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
    var imageBaseURL: URL? = nil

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
        } else if let image = loadedImage(forLine: trimmed) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: image.size.width, maxHeight: min(360, image.size.height), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The image for a line that is exactly one image link, or nil (the raw line then renders as text).
    private func loadedImage(forLine trimmed: String) -> NSImage? {
        guard let base = imageBaseURL,
              let link = NoteImageLinks.matches(in: trimmed).first,
              link.range.location == 0, link.range.length == (trimmed as NSString).length else { return nil }
        return NoteImageCache.image(at: base.appendingPathComponent(link.path))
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

/// Decoded note images by file URL, shared by the editor and the preview so redraws do not hit the disk.
@MainActor
enum NoteImageCache {
    private static let cache = NSCache<NSURL, NSImage>()

    static func image(at url: URL) -> NSImage? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}
