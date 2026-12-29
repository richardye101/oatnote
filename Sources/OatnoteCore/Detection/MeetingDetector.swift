import CoreAudio
@preconcurrency import EventKit
import Foundation
import OSLog

/// Snapshot of an active audio process (extracted from Core Audio for testability).
public struct ActiveAudioProcess: Sendable, Equatable {
    public let pid: pid_t
    public let bundleID: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(pid: pid_t, bundleID: String, isRunningInput: Bool, isRunningOutput: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// Snapshot of a relevant calendar event (extracted from EventKit for testability).
public struct CalendarMeetingCandidate: Sendable, Equatable {
    public let eventID: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let attendees: [String]
    public let meetingURL: String?

    public init(
        eventID: String,
        title: String,
        startDate: Date,
        endDate: Date,
        attendees: [String] = [],
        meetingURL: String? = nil
    ) {
        self.eventID = eventID
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.attendees = attendees
        self.meetingURL = meetingURL
    }
}

public struct MeetingDetectionConfig: Sendable, Equatable {
    public var detectCalendarEvents: Bool
    public var detectMicrophoneApps: Bool
    public var detectBrowserMicWithoutOutput: Bool
    public var calendarLeadTimeSeconds: TimeInterval
    public var micDebounceSeconds: TimeInterval
    public var snoozeDurationSeconds: TimeInterval

    public init(
        detectCalendarEvents: Bool = false,
        detectMicrophoneApps: Bool = true,
        detectBrowserMicWithoutOutput: Bool = false,
        calendarLeadTimeSeconds: TimeInterval = 120,
        micDebounceSeconds: TimeInterval = 2,
        snoozeDurationSeconds: TimeInterval = 900
    ) {
        self.detectCalendarEvents = detectCalendarEvents
        self.detectMicrophoneApps = detectMicrophoneApps
        self.detectBrowserMicWithoutOutput = detectBrowserMicWithoutOutput
        self.calendarLeadTimeSeconds = calendarLeadTimeSeconds
        self.micDebounceSeconds = micDebounceSeconds
        self.snoozeDurationSeconds = snoozeDurationSeconds
    }
}

/// Pure, deterministic evaluation engine combining calendar + mic activity signals.
public struct MeetingDetectionEvaluator: Sendable {
    public var firstSeenMicAt: [String: Date] = [:]
    public var snoozedUntil: [String: Date] = [:]

    public init() {}

    public mutating func snooze(_ meeting: DetectedMeeting, now: Date = Date(), duration: TimeInterval = 900) {
        let expiry = now.addingTimeInterval(duration)
        for key in meeting.snoozeKeys {
            snoozedUntil[key] = expiry
        }
    }

    public mutating func clearExpiredSnoozes(now: Date = Date()) {
        snoozedUntil = snoozedUntil.filter { $0.value > now }
    }

    public func isSnoozed(_ keys: [String], now: Date) -> Bool {
        keys.contains { key in
            if let until = snoozedUntil[key], until > now {
                return true
            }
            return false
        }
    }

    public mutating func evaluate(
        processes: [ActiveAudioProcess],
        calendarMeetings: [CalendarMeetingCandidate],
        config: MeetingDetectionConfig,
        ownPID: pid_t = getpid(),
        now: Date = Date()
    ) -> DetectedMeeting? {
        clearExpiredSnoozes(now: now)

        // 1. Find an active or imminent calendar meeting (within lead time before start, or currently running).
        let activeCalendar: CalendarMeetingCandidate? = config.detectCalendarEvents
            ? calendarMeetings
                .filter { candidate in
                    let startsSoon = candidate.startDate.timeIntervalSince(now) <= config.calendarLeadTimeSeconds
                    let notEnded = candidate.endDate > now
                    let startedRecently = now.timeIntervalSince(candidate.startDate) <= 600 || candidate.meetingURL != nil
                    return startsSoon && notEnded && startedRecently
                }
                .sorted { $0.startDate < $1.startDate }
                .first
            : nil

        // 2. Find an active meeting app or browser using the microphone.
        var matchedMicApp: (app: KnownMeetingApp, process: ActiveAudioProcess)?
        var currentlyActiveBundleIDs: Set<String> = []

        if config.detectMicrophoneApps {
            for process in processes where process.pid != ownPID && process.isRunningInput {
                guard let app = MeetingAppCatalog.match(bundleID: process.bundleID) else { continue }

                // For browsers, avoid false positives on quick voice memos / mic tests unless either
                // (a) the browser is also playing audio (two-way call),
                // (b) a calendar meeting is active right now, or
                // (c) the user opted into detecting any browser mic usage.
                if app.isBrowser && !process.isRunningOutput && activeCalendar == nil && !config.detectBrowserMicWithoutOutput {
                    continue
                }

                currentlyActiveBundleIDs.insert(app.bundleID)
                if firstSeenMicAt[app.bundleID] == nil {
                    firstSeenMicAt[app.bundleID] = now
                }

                if let firstSeen = firstSeenMicAt[app.bundleID],
                   now.timeIntervalSince(firstSeen) >= config.micDebounceSeconds {
                    // Prefer dedicated meeting apps over browsers.
                    if matchedMicApp == nil || (matchedMicApp?.app.isBrowser == true && !app.isBrowser) {
                        matchedMicApp = (app, process)
                    }
                }
            }
        }

        // Prune mic timestamps for apps that stopped using the microphone.
        firstSeenMicAt = firstSeenMicAt.filter { currentlyActiveBundleIDs.contains($0.key) }

        // 3. Combine both signals if both are present!
        if let cal = activeCalendar, let mic = matchedMicApp {
            let detected = DetectedMeeting(
                id: "combined:\(cal.eventID):\(mic.app.bundleID)",
                title: cal.title,
                subtitle: "\(mic.app.displayName) mic active, calendar meeting",
                reason: .calendarAndMic,
                appName: mic.app.displayName,
                appBundleID: mic.app.bundleID,
                calendarEventID: cal.eventID,
                calendarEventTitle: cal.title,
                attendees: cal.attendees,
                meetingURL: cal.meetingURL,
                detectedAt: now
            )
            if !isSnoozed(detected.snoozeKeys, now: now) {
                return detected
            }
        }

        // 4. Mic-only detection (dedicated app or two-way browser call).
        if let mic = matchedMicApp {
            let reason: DetectionReason = mic.app.isBrowser ? .browserCall : .meetingAppMic
            let detected = DetectedMeeting(
                id: "mic:\(mic.app.bundleID)",
                title: "\(mic.app.displayName) Meeting",
                subtitle: "\(mic.app.displayName) is using your microphone",
                reason: reason,
                appName: mic.app.displayName,
                appBundleID: mic.app.bundleID,
                detectedAt: now
            )
            if !isSnoozed(detected.snoozeKeys, now: now) {
                return detected
            }
        }

        // 5. Calendar-only detection (meeting starting within lead window or just started).
        if let cal = activeCalendar {
            let minutesUntil = Int(ceil(cal.startDate.timeIntervalSince(now) / 60))
            let timingText: String
            if minutesUntil > 0 {
                timingText = "Starts in \(minutesUntil) min"
            } else {
                timingText = "Starting now"
            }
            let detected = DetectedMeeting(
                id: "cal:\(cal.eventID)",
                title: cal.title,
                subtitle: timingText,
                reason: .calendar,
                appName: MeetingAppCatalog.platformName(fromURL: cal.meetingURL),
                calendarEventID: cal.eventID,
                calendarEventTitle: cal.title,
                attendees: cal.attendees,
                meetingURL: cal.meetingURL,
                detectedAt: now
            )
            if !isSnoozed(detected.snoozeKeys, now: now) {
                return detected
            }
        }

        return nil
    }
}

/// Live macOS monitor combining Core Audio hardware process inspection with EventKit calendars.
@MainActor
public final class MeetingDetector {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "MeetingDetector")
    private let eventStore = EKEventStore()
    private var evaluator = MeetingDetectionEvaluator()
    private var pollTimer: Timer?
    private var isRecordingProvider: () -> Bool
    private var onMeetingDetected: (DetectedMeeting?) -> Void
    private var onUpcomingEventsUpdated: ([CalendarMeetingCandidate]) -> Void

    public var config: MeetingDetectionConfig

    public var calendarAccessGranted: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    public init(
        config: MeetingDetectionConfig = MeetingDetectionConfig(),
        isRecording: @escaping () -> Bool,
        onMeetingDetected: @escaping (DetectedMeeting?) -> Void,
        onUpcomingEventsUpdated: @escaping ([CalendarMeetingCandidate]) -> Void = { _ in }
    ) {
        self.config = config
        self.isRecordingProvider = isRecording
        self.onMeetingDetected = onMeetingDetected
        self.onUpcomingEventsUpdated = onUpcomingEventsUpdated
    }

    public func requestCalendarAccess() async -> Bool {
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            if granted {
                pollNow()
            }
            return granted
        } catch {
            logger.error("Calendar access request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    public func start() {
        stop()
        pollNow()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollNow()
            }
        }
        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pollNow()
            }
        }
    }

    public func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        NotificationCenter.default.removeObserver(self, name: .EKEventStoreChanged, object: eventStore)
    }

    public func snooze(_ meeting: DetectedMeeting) {
        evaluator.snooze(meeting, now: Date(), duration: config.snoozeDurationSeconds)
        onMeetingDetected(nil)
    }

    public func pollNow() {
        let upcoming = config.detectCalendarEvents ? fetchUpcomingNativeCalendarMeetings() : []
        onUpcomingEventsUpdated(upcoming)

        guard !isRecordingProvider() else {
            return
        }

        let processes = Self.activeAudioProcesses()
        let detected = evaluator.evaluate(
            processes: processes,
            calendarMeetings: upcoming,
            config: config,
            ownPID: getpid(),
            now: Date()
        )
        onMeetingDetected(detected)
    }

    /// Lists processes currently capturing audio input. Safe to call off the main actor.
    public nonisolated static func activeAudioProcesses() -> [ActiveAudioProcess] {
        let logger = Logger(subsystem: "com.oatnote.app", category: "MeetingDetector")
        do {
            let hardwareProcesses = try AudioHardwareSystem.shared.processes
            var results: [ActiveAudioProcess] = []
            results.reserveCapacity(hardwareProcesses.count)
            for proc in hardwareProcesses {
                let isInput = (try? proc.isRunningInput) ?? false
                guard isInput else { continue }
                let pid = (try? proc.pid) ?? 0
                let bundleID = (try? proc.bundleID) ?? ""
                guard !bundleID.isEmpty else { continue }
                let isOutput = (try? proc.isRunningOutput) ?? false
                results.append(
                    ActiveAudioProcess(
                        pid: pid,
                        bundleID: bundleID,
                        isRunningInput: isInput,
                        isRunningOutput: isOutput
                    )
                )
            }
            return results
        } catch {
            logger.debug("Could not read CoreAudio processes: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Bundle IDs of meeting apps (canonical catalog IDs) that are capturing audio input, excluding `ownPID`.
    public nonisolated static func meetingAppsUsingMic(_ processes: [ActiveAudioProcess], ownPID: pid_t = getpid()) -> Set<String> {
        var result: Set<String> = []
        for process in processes where process.pid != ownPID && process.isRunningInput {
            guard let app = MeetingAppCatalog.match(bundleID: process.bundleID) else { continue }
            result.insert(app.bundleID)
        }
        return result
    }

    private func fetchUpcomingNativeCalendarMeetings() -> [CalendarMeetingCandidate] {
        guard calendarAccessGranted else { return [] }
        let now = Date()
        let startWindow = now.addingTimeInterval(-3600)
        let endWindow = now.addingTimeInterval(6 * 3600)
        let predicate = eventStore.predicateForEvents(withStart: startWindow, end: endWindow, calendars: nil)
        let events = eventStore.events(matching: predicate)

        return events.compactMap { event -> CalendarMeetingCandidate? in
            guard !event.isAllDay else { return nil }
            guard event.status != .canceled else { return nil }
            guard event.endDate > now else { return nil }

            let urlString = MeetingAppCatalog.extractMeetingURL(from: [
                event.url?.absoluteString,
                event.location,
                event.notes
            ])
            let attendeeNames = (event.attendees ?? []).compactMap { attendee -> String? in
                if let name = attendee.name, !name.isEmpty { return name }
                return attendee.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            }

            // Only surface events that look like actual meetings (have a video link or attendees).
            guard urlString != nil || !attendeeNames.isEmpty else { return nil }

            return CalendarMeetingCandidate(
                eventID: event.eventIdentifier ?? "\(event.title ?? "meeting")-\(event.startDate.timeIntervalSince1970)",
                title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? event.title!
                    : "Calendar Meeting",
                startDate: event.startDate,
                endDate: event.endDate,
                attendees: attendeeNames,
                meetingURL: urlString
            )
        }
        .sorted { $0.startDate < $1.startDate }
    }
}
