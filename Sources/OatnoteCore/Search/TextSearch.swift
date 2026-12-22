import Foundation

/// Case- and accent-insensitive text matching shared by the library search, the transcript
/// highlighter, and the notes highlighter, so every surface agrees on what counts as a match.
public enum TextSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func normalizedQuery(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Non-overlapping matches of `query` in `text`, in order.
    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let needle = normalizedQuery(query)
        guard !needle.isEmpty, !text.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let match = text.range(of: needle, options: options, range: searchStart..<text.endIndex) {
            found.append(match)
            searchStart = match.upperBound
        }
        return found
    }

    public static func contains(_ query: String, in text: String) -> Bool {
        let needle = normalizedQuery(query)
        guard !needle.isEmpty else { return false }
        return text.range(of: needle, options: options) != nil
    }

    public static func matchCount(of query: String, in text: String) -> Int {
        ranges(of: query, in: text).count
    }

    /// Ids of transcript lines that contain the query, in the order they were spoken.
    public static func matchingSegmentIDs(in record: MeetingRecord, query: String) -> [UUID] {
        guard !normalizedQuery(query).isEmpty else { return [] }
        return record.chronologicalSegments
            .filter { contains(query, in: $0.text) }
            .map(\.id)
    }

    public static func recordMatches(_ record: MeetingRecord, query: String) -> Bool {
        contains(query, in: record.title)
            || contains(query, in: record.notes)
            || record.segments.contains { contains(query, in: $0.text) }
    }
}
