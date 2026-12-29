import Foundation

public enum TranscriptTrack: String, Codable, Sendable, CaseIterable {
    case you = "You"
    case others = "Others"

    public var displayName: String { rawValue }
}

public struct TranscriptSegment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let speaker: TranscriptTrack
    public var speakerID: String?
    public var speakerName: String?
    public let text: String
    public let startOffset: TimeInterval
    public let endOffset: TimeInterval
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        speaker: TranscriptTrack,
        speakerID: String? = nil,
        speakerName: String? = nil,
        text: String,
        startOffset: TimeInterval,
        endOffset: TimeInterval,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.speaker = speaker
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.text = text
        self.startOffset = max(0, startOffset)
        self.endOffset = max(self.startOffset, endOffset)
        self.timestamp = timestamp
    }

    public var displaySpeakerName: String {
        if let custom = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return speaker.displayName
    }

    /// True for an Others line that no speaker has been matched to yet.
    public var isAwaitingSpeaker: Bool {
        guard speaker == .others else { return false }
        let hasID = !(speakerID ?? "").isEmpty
        let hasName = !(speakerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        return !hasID && !hasName
    }

    /// Key used to group and bulk-rename all segments belonging to the same speaker in a meeting.
    public var speakerGroupKey: String {
        if let speakerID, !speakerID.isEmpty {
            return speakerID
        }
        return displaySpeakerName
    }

    public var formattedOffset: String {
        Self.formatDuration(startOffset)
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded(.down)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

public struct MeetingRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public let startedAt: Date
    public var endedAt: Date?
    public var durationSeconds: TimeInterval
    public var notes: String
    public var segments: [TranscriptSegment]
    public var detectedApp: String?
    public var calendarEventTitle: String?
    public var attendees: [String]
    public var meetingURL: String?
    public var isUnread: Bool
    public var fileURL: URL?

    public init(
        id: UUID = UUID(),
        title: String,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        durationSeconds: TimeInterval = 0,
        notes: String = "",
        segments: [TranscriptSegment] = [],
        detectedApp: String? = nil,
        calendarEventTitle: String? = nil,
        attendees: [String] = [],
        meetingURL: String? = nil,
        isUnread: Bool = false,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.notes = notes
        self.segments = segments
        self.detectedApp = detectedApp
        self.calendarEventTitle = calendarEventTitle
        self.attendees = attendees
        self.meetingURL = meetingURL
        self.isUnread = isUnread
        self.fileURL = fileURL
    }

    public var chronologicalSegments: [TranscriptSegment] {
        segments.sorted { lhs, rhs in
            if abs(lhs.startOffset - rhs.startOffset) > 0.05 {
                return lhs.startOffset < rhs.startOffset
            }
            return lhs.timestamp < rhs.timestamp
        }
    }

    public var wordCount: Int {
        segments.reduce(0) { count, segment in
            count + segment.text.split(whereSeparator: \.isWhitespace).count
        }
    }

    public var formattedDuration: String {
        TranscriptSegment.formatDuration(durationSeconds)
    }
}

public enum DetectionReason: String, Sendable, Equatable {
    case calendar = "Calendar event starting"
    case meetingAppMic = "Meeting app using microphone"
    case browserCall = "Browser call active"
    case calendarAndMic = "Calendar meeting & microphone active"
    case manualTest = "Test trigger"
}

public struct DetectedMeeting: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let reason: DetectionReason
    public let appName: String?
    public let appBundleID: String?
    public let calendarEventID: String?
    public let calendarEventTitle: String?
    public let attendees: [String]
    public let meetingURL: String?
    public let detectedAt: Date

    public init(
        id: String,
        title: String,
        subtitle: String,
        reason: DetectionReason,
        appName: String? = nil,
        appBundleID: String? = nil,
        calendarEventID: String? = nil,
        calendarEventTitle: String? = nil,
        attendees: [String] = [],
        meetingURL: String? = nil,
        detectedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.reason = reason
        self.appName = appName
        self.appBundleID = appBundleID
        self.calendarEventID = calendarEventID
        self.calendarEventTitle = calendarEventTitle
        self.attendees = attendees
        self.meetingURL = meetingURL
        self.detectedAt = detectedAt
    }

    public var snoozeKeys: [String] {
        var keys: [String] = [id]
        if let calendarEventID { keys.append("cal:\(calendarEventID)") }
        if let appBundleID { keys.append("app:\(appBundleID)") }
        return keys
    }
}
