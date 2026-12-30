import Foundation

/// Persists meeting notes and transcripts as plain Markdown files with YAML frontmatter.
/// Everything stays strictly on disk in the user's chosen directory (default: ~/Documents/Oatnote).
public final class TranscriptStore: @unchecked Sendable {
    public static var defaultDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        return documents.appendingPathComponent("Oatnote", isDirectory: true)
    }

    private let lock = NSLock()
    private var _directory: URL

    public var directory: URL {
        lock.withLock { _directory }
    }

    public init(directory: URL = TranscriptStore.defaultDirectory) {
        self._directory = directory
    }

    public func setDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        lock.withLock { _directory = url }
    }

    public func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Saves or updates a meeting record on disk as a Markdown file and returns the file URL.
    /// When the title changes, the file is renamed to match it (written under the new name first,
    /// then the old file is removed) so the filename on disk always reflects the meeting title.
    @discardableResult
    public func save(_ record: MeetingRecord) throws -> URL {
        try ensureDirectoryExists()
        return try fileLock.withLock {
            let destinationURL = resolveFileURL(for: record)
            let markdown = Self.serializeMarkdown(record)
            try markdown.write(to: destinationURL, atomically: true, encoding: .utf8)

            if let previous = record.fileURL,
               previous.standardizedFileURL != destinationURL.standardizedFileURL,
               FileManager.default.fileExists(atPath: previous.path),
               Self.meetingID(atFile: previous) == record.id {
                try? FileManager.default.removeItem(at: previous)
            }
            return destinationURL
        }
    }

    /// Loads all saved Markdown meeting files from the configured directory, newest first.
    /// Files written by Oatnote whose names no longer match their title are renamed in place.
    public func loadAll() throws -> [MeetingRecord] {
        try ensureDirectoryExists()
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var records: [MeetingRecord] = []
        for url in contents where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  var record = Self.parseMarkdown(text, fileURL: url) else { continue }
            if Self.frontmatterID(in: text) == record.id,
               let renamed = renameToMatchTitleIfNeeded(record, at: url) {
                record.fileURL = renamed
            }
            records.append(record)
        }

        return records.sorted { $0.startedAt > $1.startedAt }
    }

    public func delete(_ record: MeetingRecord) throws {
        guard let url = record.fileURL else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Attachments

    public var attachmentsDirectory: URL {
        directory.appendingPathComponent("attachments", isDirectory: true)
    }

    /// Writes a pasted note image and returns its path relative to `directory`.
    public func saveAttachment(pngData: Data, meetingID: UUID) throws -> String {
        try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
        let suffix = String(UUID().uuidString.prefix(8).lowercased())
        let fileName = "\(meetingID.uuidString)-\(suffix).png"
        try pngData.write(to: attachmentsDirectory.appendingPathComponent(fileName), options: .atomic)
        return "attachments/\(fileName)"
    }

    /// Removes every image saved for a meeting, except images still linked from the notes of
    /// `keeping` meetings (pasted notes can carry another meeting's image link). Best effort.
    public func deleteAttachments(for meetingID: UUID, keeping others: [MeetingRecord] = []) {
        let referenced = Set(others.filter { $0.id != meetingID }.flatMap { NoteImageLinks.matches(in: $0.notes).map(\.path) })
        let prefix = "\(meetingID.uuidString)-"
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: attachmentsDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "png"
            && !referenced.contains("attachments/\(file.lastPathComponent)") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Removes pasted images that no Markdown file in the folder links to any more, such as one
    /// pasted and then undone. Links are read from each file's raw text, so a note the parser
    /// can't read still keeps its images. Only files named the way `saveAttachment` names them
    /// are touched, and only those last changed before `cutoff`. Returns how many were removed.
    @discardableResult
    public func pruneUnlinkedAttachments(olderThan cutoff: Date) -> Int {
        let fm = FileManager.default
        guard let images = try? fm.contentsOfDirectory(
            at: attachmentsDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ), !images.isEmpty,
        let notes = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return 0 }

        var linked = Set<String>()
        for url in notes where url.pathExtension.lowercased() == "md" {
            // A note that can't be read might link anything, so keep every image.
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
            for link in NoteImageLinks.matches(in: text) { linked.insert(link.path) }
        }

        var removed = 0
        for image in images where Self.isSavedAttachmentName(image.lastPathComponent)
            && !linked.contains("attachments/\(image.lastPathComponent)") {
            guard let modified = try? image.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < cutoff else { continue }
            if (try? fm.removeItem(at: image)) != nil { removed += 1 }
        }
        return removed
    }

    /// Matches `<meeting UUID>-<8 hex>.png`, the names `saveAttachment` writes.
    private static func isSavedAttachmentName(_ name: String) -> Bool {
        guard name.hasSuffix(".png") else { return false }
        let stem = name.dropLast(4)
        guard stem.count == 36 + 1 + 8, UUID(uuidString: String(stem.prefix(36))) != nil,
              stem.dropFirst(36).first == "-" else { return false }
        return stem.suffix(8).allSatisfy(\.isHexDigit)
    }

    // MARK: - Filenames

    private let fileLock = NSLock()

    /// Picks the file a record should be written to: its current file if the name already matches
    /// the title, otherwise the first free (or already-owned) "<date> <title>[ (n)].md" path.
    func resolveFileURL(for record: MeetingRecord) -> URL {
        let baseName = Self.makeFilenameStem(title: record.title, date: record.startedAt)
        if let existing = record.fileURL,
           Self.stem(existing.deletingPathExtension().lastPathComponent, matches: baseName) {
            return existing
        }

        var candidate = directory.appendingPathComponent("\(baseName).md")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path),
              Self.meetingID(atFile: candidate) != record.id {
            candidate = directory.appendingPathComponent("\(baseName) (\(suffix)).md")
            suffix += 1
        }
        return candidate
    }

    /// Moves an existing file to the name matching its title. Returns the new URL if it moved.
    private func renameToMatchTitleIfNeeded(_ record: MeetingRecord, at url: URL) -> URL? {
        fileLock.withLock {
            var located = record
            located.fileURL = url
            let target = resolveFileURL(for: located)
            guard target.standardizedFileURL != url.standardizedFileURL,
                  !FileManager.default.fileExists(atPath: target.path) else { return nil }
            do {
                try FileManager.default.moveItem(at: url, to: target)
                return target
            } catch {
                return nil
            }
        }
    }

    public func makeUniqueFileURL(for record: MeetingRecord) -> URL {
        var fresh = record
        fresh.fileURL = nil
        return resolveFileURL(for: fresh)
    }

    /// "2026-12-21 10-09 AIOS Standup Dec 21st"
    public static func makeFilenameStem(title: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        let datePrefix = formatter.string(from: date)
        let name = sanitizeFilename(title)
        return name.isEmpty ? "\(datePrefix) Meeting" : "\(datePrefix) \(name)"
    }

    /// Keeps the title readable while removing characters macOS paths can't hold.
    public static func sanitizeFilename(_ raw: String) -> String {
        let replaced = raw.unicodeScalars.map { scalar -> String in
            if scalar == "/" || scalar == ":" || scalar == "\\" { return "-" }
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return " " }
            return String(scalar)
        }.joined()
        var cleaned = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.count > 80 {
            cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned
    }

    static func stem(_ stem: String, matches baseName: String) -> Bool {
        if stem == baseName { return true }
        guard stem.hasPrefix(baseName + " ("), stem.hasSuffix(")") else { return false }
        let number = stem.dropFirst(baseName.count + 2).dropLast()
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// Reads just the frontmatter `id:` from a file on disk.
    static func meetingID(atFile url: URL) -> UUID? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1024) else { return nil }
        return frontmatterID(in: String(decoding: data, as: UTF8.self))
    }

    static func frontmatterID(in text: String) -> UUID? {
        guard text.hasPrefix("---") else { return nil }
        for line in text.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: false).dropFirst() {
            if line.hasPrefix("---") { break }
            if line.hasPrefix("id:") {
                return UUID(uuidString: line.dropFirst(3).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    // MARK: - Markdown Serialization & Parsing

    /// `sourceMarkers` adds the hidden per-line source comments; leave them out of text meant for other people.
    public static func serializeMarkdown(_ record: MeetingRecord, sourceMarkers: Bool = true) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var lines: [String] = []
        lines.append("---")
        lines.append("id: \(record.id.uuidString)")
        lines.append("title: \(yamlQuote(record.title))")
        lines.append("started_at: \(iso.string(from: record.startedAt))")
        if let endedAt = record.endedAt {
            lines.append("ended_at: \(iso.string(from: endedAt))")
        }
        lines.append("duration_seconds: \(Int(record.durationSeconds.rounded()))")
        if let app = record.detectedApp, !app.isEmpty {
            lines.append("detected_app: \(yamlQuote(app))")
        }
        if let calTitle = record.calendarEventTitle, !calTitle.isEmpty {
            lines.append("calendar_event: \(yamlQuote(calTitle))")
        }
        if let meetingURL = record.meetingURL, !meetingURL.isEmpty {
            lines.append("meeting_url: \(yamlQuote(meetingURL))")
        }
        if record.isUnread {
            lines.append("unread: true")
        }
        if !record.attendees.isEmpty {
            lines.append("attendees:")
            for attendee in record.attendees {
                lines.append("  - \(yamlQuote(attendee))")
            }
        }
        lines.append("---")
        lines.append("")
        lines.append("# \(record.title)")
        lines.append("")
        lines.append("## Notes")
        lines.append("")
        let trimmedNotes = record.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(trimmedNotes.isEmpty ? "_No notes taken._" : trimmedNotes)
        lines.append("")
        lines.append("## Transcript")
        lines.append("")

        let ordered = record.chronologicalSegments
        if ordered.isEmpty {
            lines.append("_No transcript captured yet._")
        } else {
            for segment in ordered {
                let cleanText = segment.text
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanText.isEmpty else { continue }
                lines.append("- **[\(segment.formattedOffset)] \(segment.displaySpeakerName):** \(cleanText)\(sourceMarkers ? Self.sourceMarker(for: segment) : "")")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func parseMarkdown(_ text: String, fileURL: URL? = nil) -> MeetingRecord? {
        var frontmatter: [String: String] = [:]
        var attendees: [String] = []
        var body = text

        if text.hasPrefix("---\n") {
            let afterOpen = text.dropFirst(4)
            if let closeRange = afterOpen.range(of: "\n---\n") {
                let yamlBlock = String(afterOpen[..<closeRange.lowerBound])
                body = String(afterOpen[closeRange.upperBound...])
                var inAttendees = false
                for rawLine in yamlBlock.components(separatedBy: .newlines) {
                    if inAttendees && rawLine.hasPrefix("  - ") {
                        attendees.append(yamlUnquote(String(rawLine.dropFirst(4))))
                        continue
                    } else if !rawLine.hasPrefix("  ") {
                        inAttendees = false
                    }
                    guard let colon = rawLine.firstIndex(of: ":") else { continue }
                    let key = String(rawLine[..<colon]).trimmingCharacters(in: .whitespaces)
                    let value = String(rawLine[rawLine.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if key == "attendees" {
                        inAttendees = true
                    } else {
                        frontmatter[key] = yamlUnquote(value)
                    }
                }
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let id = frontmatter["id"].flatMap(UUID.init(uuidString:)) ?? UUID()
        let fallbackTitle = fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled meeting"
        let title = frontmatter["title"] ?? fallbackTitle
        let startedAt = frontmatter["started_at"].flatMap { iso.date(from: $0) }
            ?? (try? fileURL?.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? Date()
        let endedAt = frontmatter["ended_at"].flatMap { iso.date(from: $0) }
        let durationSeconds = frontmatter["duration_seconds"].flatMap(Double.init) ?? 0

        let notesSection = extractNotesSection(from: body)
        let notes = (notesSection == "_No notes taken._") ? "" : notesSection

        let transcriptSection = extractTranscriptSection(from: body)
        let segments = parseTranscriptLines(transcriptSection, meetingStart: startedAt)

        let isUnread = frontmatter["unread"]?.lowercased() == "true"

        return MeetingRecord(
            id: id,
            title: title,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: durationSeconds,
            notes: notes,
            segments: segments,
            detectedApp: frontmatter["detected_app"],
            calendarEventTitle: frontmatter["calendar_event"],
            attendees: attendees,
            meetingURL: frontmatter["meeting_url"],
            isUnread: isUnread,
            fileURL: fileURL
        )
    }

    private static func extractNotesSection(from body: String) -> String {
        let marker = "## Notes"
        guard let startRange = body.range(of: marker) else { return "" }
        let afterHeading = body[startRange.upperBound...]
        // Split specifically on the last `## Transcript` delimiter so `## ` subheadings
        // written inside the user's Markdown notes are preserved intact.
        let remainder: Substring
        if let transcriptRange = afterHeading.range(of: "\n## Transcript", options: .backwards) {
            remainder = afterHeading[..<transcriptRange.lowerBound]
        } else {
            remainder = afterHeading
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A hidden HTML comment after a transcript line recording whether it came from your mic or the
    /// call, and which voice it belongs to. Written only when the label alone can't tell: a line
    /// with a voice ID, a mic line not labelled You, or a call line labelled You.
    static func sourceMarker(for segment: TranscriptSegment) -> String {
        let id = segment.speakerID?.replacingOccurrences(of: "-->", with: "").trimmingCharacters(in: .whitespaces)
        let labelSaysYou = segment.displaySpeakerName == TranscriptTrack.you.rawValue
        let labelMatchesTrack = (segment.speaker == .you) == labelSaysYou
        guard (id?.isEmpty == false) || !labelMatchesTrack else { return "" }
        let source = segment.speaker == .you ? "mic" : "call"
        if let id, !id.isEmpty { return " <!-- \(source) \(id) -->" }
        return " <!-- \(source) -->"
    }

    private static func extractTranscriptSection(from body: String) -> String {
        let marker = "\n## Transcript"
        if let startRange = body.range(of: marker, options: .backwards) {
            return body[startRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let fallback = body.range(of: "## Transcript", options: .backwards) {
            return body[fallback.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func parseTranscriptLines(_ section: String, meetingStart: Date) -> [TranscriptSegment] {
        guard !section.isEmpty, section != "_No transcript captured yet._" else { return [] }
        // Matches: - **[00:14] You:** Hello everyone  or  - **[00:19] Speaker 1:** Sounds good  or  - **[00:25] Alex:** Agreed
        // with an optional source marker at the end: <!-- mic speaker-3 -->
        let pattern = #"^- \*\*\[([0-9:]+)\]\s+(.+?):\*\*\s+(.+?)(?:\s+<!-- (mic|call)(?: (.+?))? -->)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var results: [TranscriptSegment] = []
        for line in section.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let match = regex.firstMatch(in: line, range: fullRange), match.numberOfRanges == 6 else {
                continue
            }
            func group(_ i: Int) -> String? {
                let range = match.range(at: i)
                return range.location == NSNotFound ? nil : nsLine.substring(with: range)
            }
            let timeString = nsLine.substring(with: match.range(at: 1))
            let speakerLabel = nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let text = nsLine.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
            let offset = parseDuration(timeString)
            let speaker: TranscriptTrack
            let speakerID: String?
            if let source = group(4) {
                speaker = source == "mic" ? .you : .others
                speakerID = group(5)
            } else {
                // Written before the marker: the label is all there is.
                speaker = speakerLabel == TranscriptTrack.you.rawValue ? .you : .others
                speakerID = speaker == .you ? nil : speakerLabel
            }
            let customName: String? = speakerLabel == speaker.rawValue ? nil : speakerLabel
            results.append(
                TranscriptSegment(
                    speaker: speaker,
                    speakerID: speakerID,
                    speakerName: customName,
                    text: text,
                    startOffset: offset,
                    endOffset: offset,
                    timestamp: meetingStart.addingTimeInterval(offset)
                )
            )
        }
        return results
    }

    private static func parseDuration(_ string: String) -> TimeInterval {
        let parts = string.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return 0
        }
    }

    private static func yamlQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }

    private static func yamlUnquote(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
            trimmed = trimmed
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return trimmed
    }
}
