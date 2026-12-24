import Foundation

/// What one speaker sounded like in one meeting.
public struct MeetingVoice: Codable, Equatable, Sendable {
    /// The average of what was actually heard.
    public var embedding: [Float]
    /// The saved voice this speaker was matched to, if any. Renaming the speaker to someone else
    /// corrects that saved voice.
    public var matchedVoiceprintID: String?
    public var sampleCount: Int

    public init(embedding: [Float], matchedVoiceprintID: String? = nil, sampleCount: Int = 1) {
        self.embedding = embedding
        self.matchedVoiceprintID = matchedVoiceprintID
        self.sampleCount = sampleCount
    }
}

/// Keeps each meeting's speaker voices on disk, keyed by speaker ID and name, so renaming a
/// speaker in any past meeting can teach Oatnote that voice, even after the app restarts.
///
/// Files live in a hidden `.voices` folder inside the transcripts folder, one per meeting.
public final class MeetingVoiceStore: @unchecked Sendable {
    private let lock = NSLock()
    private var directory: URL

    public init(directory: URL = TranscriptStore.defaultDirectory) {
        self.directory = directory
    }

    public func setDirectory(_ url: URL) {
        lock.withLock { directory = url }
    }

    private func fileURL(for meetingID: UUID) -> URL {
        lock.withLock {
            directory
                .appendingPathComponent(".voices", isDirectory: true)
                .appendingPathComponent("\(meetingID.uuidString).json")
        }
    }

    public func load(_ meetingID: UUID) -> [String: MeetingVoice] {
        guard let data = try? Data(contentsOf: fileURL(for: meetingID)),
              let voices = try? JSONDecoder().decode([String: MeetingVoice].self, from: data) else { return [:] }
        return voices
    }

    /// Adds `voices` to what is already stored for the meeting (a resumed meeting keeps the voices
    /// from before) and returns the result.
    @discardableResult
    public func merge(_ voices: [String: MeetingVoice], into meetingID: UUID) throws -> [String: MeetingVoice] {
        var all = load(meetingID)
        all.merge(voices) { _, new in new }
        let url = fileURL(for: meetingID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: url, options: .atomic)
        return all
    }

    public func delete(_ meetingID: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: meetingID))
    }
}
