import Foundation

/// Drops microphone lines that are only the call's audio coming back out of the laptop speakers.
///
/// Without headphones, the mic hears the other people through the speakers, so both tracks
/// transcribe the same words about a second apart. The system track is the clean copy, so a mic
/// line whose words are almost all spoken on the system track at the same moment is treated as
/// an echo. The system track is never filtered.
public enum EchoFilter {
    /// How far apart (seconds) an echo and its source may start or end.
    static let window: TimeInterval = 3
    /// Short lines ("Yeah.") must sit much closer to their source to count.
    static let shortWindow: TimeInterval = 1.5
    static let shortLineWordCount = 3
    /// Share of the mic line's words that must appear in the nearby system lines.
    static let coverageThreshold = 0.6

    public static func isEcho(_ mic: TranscriptSegment, of systemSegments: [TranscriptSegment]) -> Bool {
        guard mic.speaker == .you else { return false }
        let micWords = words(in: mic.text)
        guard !micWords.isEmpty else { return false }

        let pad = micWords.count <= shortLineWordCount ? shortWindow : window
        let nearby = systemSegments.filter {
            $0.speaker == .others
                && $0.startOffset <= mic.endOffset + pad
                && $0.endOffset >= mic.startOffset - pad
        }
        guard !nearby.isEmpty else { return false }
        return wordsAreEcho(micWords, of: nearby.map(\.text))
    }

    /// Same test for live preview text, which has no timing yet: `systemTexts` should be the
    /// call's in-progress text plus its most recent finished lines.
    public static func isEcho(text micText: String, of systemTexts: [String]) -> Bool {
        let micWords = words(in: micText)
        guard !micWords.isEmpty, !systemTexts.isEmpty else { return false }
        return wordsAreEcho(micWords, of: systemTexts)
    }

    private static func wordsAreEcho(_ micWords: [String], of systemTexts: [String]) -> Bool {
        var available: [String: Int] = [:]
        for text in systemTexts {
            for word in words(in: text) { available[word, default: 0] += 1 }
        }
        var covered = 0
        for word in micWords where (available[word] ?? 0) > 0 {
            available[word]! -= 1
            covered += 1
        }
        let coverage = Double(covered) / Double(micWords.count)
        return micWords.count <= shortLineWordCount ? coverage >= 1 : coverage >= coverageThreshold
    }

    /// The record's lines with every mic echo removed. System lines are kept as they are.
    public static func removingEchoes(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let system = segments.filter { $0.speaker == .others }
        guard !system.isEmpty else { return segments }
        return segments.filter { !isEcho($0, of: system) }
    }

    static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
