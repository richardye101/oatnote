import Foundation

public enum SpeakerRename {
    /// Renames the lines that share one voice on one track: your mic and the call are never mixed,
    /// even when the same voice was heard on both. Only the shown name changes; each line keeps
    /// its voice ID, so the grouping stays as it was and renaming again finds the same lines.
    public static func renaming(
        _ segments: [TranscriptSegment],
        track: TranscriptTrack,
        groupKey: String,
        to newName: String
    ) -> [TranscriptSegment] {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return segments }
        return segments.map { segment in
            guard segment.speaker == track, segment.speakerGroupKey == groupKey else { return segment }
            var renamed = segment
            if renamed.speakerID == nil {
                // Lines without a voice ID are grouped by name; pin the group before the name changes.
                renamed.speakerID = groupKey
            }
            renamed.speakerName = trimmed
            return renamed
        }
    }
}
