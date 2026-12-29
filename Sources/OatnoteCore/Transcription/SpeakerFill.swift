import Foundation

public enum SpeakerFill {
    /// Gives every Others line still awaiting a speaker the identity of the nearest identified
    /// Others line, or a fresh "Speaker N" when none is identified.
    public static func fillingUnidentified(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        guard segments.contains(where: \.isAwaitingSpeaker) else { return segments }

        let identified = segments.filter { $0.speaker == .others && !$0.isAwaitingSpeaker }
        var fallbackID = ""
        var fallbackName = ""
        if identified.isEmpty {
            var maxN = 0
            for segment in segments {
                guard let id = segment.speakerID, id.hasPrefix("speaker-"),
                      let n = Int(id.dropFirst("speaker-".count)) else { continue }
                maxN = max(maxN, n)
            }
            fallbackID = "speaker-\(maxN + 1)"
            fallbackName = "Speaker \(maxN + 1)"
        }

        return segments.map { segment in
            guard segment.isAwaitingSpeaker else { return segment }
            var filled = segment
            if identified.isEmpty {
                filled.speakerID = fallbackID
                filled.speakerName = fallbackName
            } else {
                var best = identified[0]
                var bestDistance = abs(best.startOffset - segment.startOffset)
                for candidate in identified.dropFirst() {
                    let distance = abs(candidate.startOffset - segment.startOffset)
                    if distance < bestDistance
                        || (distance == bestDistance && candidate.startOffset < best.startOffset) {
                        best = candidate
                        bestDistance = distance
                    }
                }
                filled.speakerID = best.speakerID
                filled.speakerName = best.speakerName
            }
            return filled
        }
    }
}
