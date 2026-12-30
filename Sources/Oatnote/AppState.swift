import AppKit
import Foundation
import OatnoteCore
import Observation
import OSLog
import ServiceManagement

public enum FloatingWindowMode: Equatable {
    case hidden
    case prompt(DetectedMeeting)
    case recordingBubble
    case meetingEnding
}

@MainActor
@Observable
public final class AppState {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "AppState")
    private let defaults = UserDefaults.standard

    public let store: TranscriptStore
    public let voiceprintStore: VoiceprintStore
    public let meetingVoiceStore: MeetingVoiceStore
    private let updateChecker = UpdateChecker()
    private var updateTimer: Timer?
    private var detector: MeetingDetector?
    private var activeSession: RecordingSession?
    private var meetingEndTimer: Timer?
    private var meetingEndWatcher = MeetingEndWatcher()
    private var isReadingAudioProcesses = false
    private var isStopping = false

    // Floating bubble & main app window state
    public var floatingMode: FloatingWindowMode = .hidden
    /// Seconds left before the recording stops because the meeting app released the mic.
    public var meetingEndSecondsLeft: Int?
    public var selectedMeetingID: UUID?
    public var activeRecordingID: UUID?
    public var isMainWindowVisible = false {
        didSet { updateFloatingBubbleVisibility() }
    }
    public var isBubbleTemporarilyHidden = false {
        didSet { updateFloatingBubbleVisibility() }
    }
    /// The main window is open (not closed or minimized), even if another app is in front of it.
    public var isMainWindowOpen = false {
        didSet { updateFloatingBubbleVisibility() }
    }

    // Active recording / notepad state
    public var isRecording = false
    public var isPaused = false
    public var activeTitle = "Untitled meeting"
    public var activeNotes = ""
    public var activeFileURL: URL?
    public var elapsedSeconds: TimeInterval = 0
    public var micLevel: Float = 0
    public var systemLevel: Float = 0
    public var liveSegments: [TranscriptSegment] = []
    public var volatileYou = ""
    public var volatileOthers = ""
    public var isSystemAudioActive = false

    // Detection state
    public var detectedMeeting: DetectedMeeting?
    private var lastRealDetectionAt: Date?
    private let promptGracePeriodSeconds: TimeInterval = 45

    // Recording transition guards
    private var isStartingSession = false
    private var stopRequestedDuringStart = false

    // Local library & speaker voiceprint state
    public var savedMeetings: [MeetingRecord] = []
    public var savedVoiceprints: [SavedVoiceprint] = []
    /// Each meeting's speaker voices, loaded from `meetingVoiceStore` on first use.
    private var voicesByMeeting: [UUID: [String: MeetingVoice]] = [:]

    // Feedback banners
    public var statusMessage: String?
    public var warningMessage: String?
    public var errorMessage: String?

    // Permissions & login item
    public var hasMicrophonePermission = MicrophoneCapture.hasPermission
    public var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    // Auto-updates
    public var availableUpdate: AppRelease?
    public var isCheckingForUpdates = false
    public var isInstallingUpdate = false
    public var updateStatusMessage: String?
    public var currentVersionString: String { UpdateChecker.currentAppVersion.description }

    // User settings
    public var storageDirectory: URL {
        didSet {
            defaults.set(storageDirectory.path, forKey: Keys.storagePath)
            try? store.setDirectory(storageDirectory)
            voiceprintStore.setDirectory(storageDirectory)
            meetingVoiceStore.setDirectory(storageDirectory)
            voicesByMeeting = [:]
            reloadSavedMeetings()
            reloadVoiceprints()
        }
    }

    public var detectMicrophoneApps: Bool {
        didSet {
            defaults.set(detectMicrophoneApps, forKey: Keys.detectMic)
            syncDetectorConfig()
        }
    }

    public var detectBrowserMicWithoutOutput: Bool {
        didSet {
            defaults.set(detectBrowserMicWithoutOutput, forKey: Keys.detectBrowserMic)
            syncDetectorConfig()
        }
    }

    public var openAppWindowOnRecord: Bool {
        didSet {
            defaults.set(openAppWindowOnRecord, forKey: Keys.openAppWindowOnRecord)
        }
    }

    /// When on, the bubble stays hidden for as long as the Oatnote window is open, even while
    /// you're in another app. When off, it only hides while Oatnote is the app in front.
    public var hideBubbleWhileWindowOpen: Bool {
        didSet {
            defaults.set(hideBubbleWhileWindowOpen, forKey: Keys.hideBubbleWhileWindowOpen)
            updateFloatingBubbleVisibility()
        }
    }

    public var showFloatingBubbleWhileRecording: Bool {
        didSet {
            defaults.set(showFloatingBubbleWhileRecording, forKey: Keys.showFloatingBubble)
            if showFloatingBubbleWhileRecording {
                isBubbleTemporarilyHidden = false
            }
            updateFloatingBubbleVisibility()
        }
    }

    public var enableSpeakerDiarization: Bool {
        didSet {
            defaults.set(enableSpeakerDiarization, forKey: Keys.enableSpeakerDiarization)
        }
    }

    public var diarizeMicrophone: Bool {
        didSet {
            defaults.set(diarizeMicrophone, forKey: Keys.diarizeMicrophone)
        }
    }

    public var cancelSpeakerEcho: Bool {
        didSet {
            defaults.set(cancelSpeakerEcho, forKey: Keys.cancelSpeakerEcho)
        }
    }

    public var autoStopOnMeetingEnd: Bool {
        didSet {
            defaults.set(autoStopOnMeetingEnd, forKey: Keys.autoStopOnMeetingEnd)
            if !autoStopOnMeetingEnd {
                meetingEndWatcher.keepRecording()
                clearMeetingEndCountdown()
            }
        }
    }

    public var diarizationSensitivity: DiarizationSensitivity {
        didSet {
            defaults.set(diarizationSensitivity.rawValue, forKey: Keys.diarizationSensitivity)
        }
    }

    public var onFloatingModeChanged: ((FloatingWindowMode) -> Void)?
    public var onOpenMainWindow: (() -> Void)?

    private enum Keys {
        static let storagePath = "oatnote.storagePath"
        static let detectMic = "oatnote.detectMic"
        static let detectBrowserMic = "oatnote.detectBrowserMic"
        static let openAppWindowOnRecord = "oatnote.openAppWindowOnRecord"
        static let showFloatingBubble = "oatnote.showFloatingBubble"
        static let hideBubbleWhileWindowOpen = "oatnote.hideBubbleWhileWindowOpen"
        static let enableSpeakerDiarization = "oatnote.enableSpeakerDiarization"
        static let diarizeMicrophone = "oatnote.diarizeMicrophone"
        static let diarizationSensitivity = "oatnote.diarizationSensitivity"
        static let cancelSpeakerEcho = "oatnote.cancelSpeakerEcho"
        static let autoStopOnMeetingEnd = "oatnote.autoStopOnMeetingEnd"
    }

    public init() {
        let initialDir: URL
        if let savedPath = UserDefaults.standard.string(forKey: Keys.storagePath), !savedPath.isEmpty {
            initialDir = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            initialDir = TranscriptStore.defaultDirectory
        }
        self.storageDirectory = initialDir
        self.store = TranscriptStore(directory: initialDir)
        self.voiceprintStore = VoiceprintStore(directory: initialDir)
        self.meetingVoiceStore = MeetingVoiceStore(directory: initialDir)

        let defaults = UserDefaults.standard
        self.detectMicrophoneApps = defaults.object(forKey: Keys.detectMic) as? Bool ?? true
        self.detectBrowserMicWithoutOutput = defaults.object(forKey: Keys.detectBrowserMic) as? Bool ?? false
        self.openAppWindowOnRecord = defaults.object(forKey: Keys.openAppWindowOnRecord) as? Bool ?? false
        self.showFloatingBubbleWhileRecording = defaults.object(forKey: Keys.showFloatingBubble) as? Bool ?? true
        self.hideBubbleWhileWindowOpen = defaults.object(forKey: Keys.hideBubbleWhileWindowOpen) as? Bool ?? false
        self.enableSpeakerDiarization = defaults.object(forKey: Keys.enableSpeakerDiarization) as? Bool ?? true
        self.diarizeMicrophone = defaults.object(forKey: Keys.diarizeMicrophone) as? Bool ?? true
        self.cancelSpeakerEcho = defaults.object(forKey: Keys.cancelSpeakerEcho) as? Bool ?? true
        self.autoStopOnMeetingEnd = defaults.object(forKey: Keys.autoStopOnMeetingEnd) as? Bool ?? true
        self.diarizationSensitivity = defaults.string(forKey: Keys.diarizationSensitivity)
            .flatMap(DiarizationSensitivity.init(rawValue:)) ?? .balanced

        try? store.ensureDirectoryExists()
        reloadSavedMeetings()
        reloadVoiceprints()
        pruneUnlinkedNoteImages()
        setupDetector()
        scheduleUpdateChecks()
    }

    private func setupDetector() {
        let config = MeetingDetectionConfig(
            detectCalendarEvents: false,
            detectMicrophoneApps: detectMicrophoneApps,
            detectBrowserMicWithoutOutput: detectBrowserMicWithoutOutput
        )
        let detector = MeetingDetector(
            config: config,
            isRecording: { [weak self] in
                guard let self else { return false }
                return self.isRecording || self.isStartingSession
            },
            onMeetingDetected: { [weak self] meeting in
                self?.handleDetectedMeeting(meeting)
            }
        )
        self.detector = detector
        detector.start()
    }

    private func syncDetectorConfig() {
        detector?.config = MeetingDetectionConfig(
            detectCalendarEvents: false,
            detectMicrophoneApps: detectMicrophoneApps,
            detectBrowserMicWithoutOutput: detectBrowserMicWithoutOutput
        )
        detector?.pollNow()
    }

    private func handleDetectedMeeting(_ meeting: DetectedMeeting?) {
        guard !isRecording else { return }

        if let meeting {
            lastRealDetectionAt = Date()
            detectedMeeting = meeting
            setFloatingMode(.prompt(meeting))
            return
        }

        // Keep manual test prompts open until the user clicks Record or Dismiss.
        if case .prompt(let current) = floatingMode, current.reason == .manualTest {
            return
        }

        // Keep real meeting prompts visible for a generous grace period so brief mic mutes
        // or poll gaps never make the pop-up vanish before you can click it.
        if case .prompt = floatingMode,
           let lastSeen = lastRealDetectionAt,
           Date().timeIntervalSince(lastSeen) < promptGracePeriodSeconds {
            return
        }

        detectedMeeting = nil
        if case .prompt = floatingMode {
            setFloatingMode(.hidden)
        }
    }

    public func setFloatingMode(_ mode: FloatingWindowMode) {
        floatingMode = mode
        onFloatingModeChanged?(mode)
    }

    public func openMainWindow(selectLive: Bool = false) {
        if selectLive, let liveID = activeRecordingID {
            selectedMeetingID = liveID
        }
        onOpenMainWindow?()
    }

    public var isFloatingBubbleVisible: Bool {
        if case .recordingBubble = floatingMode { return true }
        return false
    }

    public func toggleFloatingBubbleHidden() {
        if isFloatingBubbleVisible {
            isBubbleTemporarilyHidden = true
        } else {
            isBubbleTemporarilyHidden = false
            if !showFloatingBubbleWhileRecording {
                showFloatingBubbleWhileRecording = true
            }
        }
        updateFloatingBubbleVisibility()
    }

    private func updateFloatingBubbleVisibility() {
        guard isRecording || activeSession != nil else { return }
        if meetingEndSecondsLeft != nil || isStopping { return }
        let hiddenByOpenWindow = hideBubbleWhileWindowOpen && isMainWindowOpen
        let shouldShow = showFloatingBubbleWhileRecording && !isBubbleTemporarilyHidden
            && !isMainWindowVisible && !hiddenByOpenWindow
        let desired: FloatingWindowMode = shouldShow ? .recordingBubble : .hidden
        if floatingMode != desired {
            setFloatingMode(desired)
        }
    }

    // MARK: - Recording Lifecycle

    public func startRecording(from detected: DetectedMeeting? = nil, calendarCandidate: CalendarMeetingCandidate? = nil) {
        guard !isRecording, !isStartingSession, activeSession == nil else {
            openMainWindow(selectLive: true)
            return
        }

        errorMessage = nil
        warningMessage = nil
        liveSegments = []
        volatileYou = ""
        volatileOthers = ""
        elapsedSeconds = 0

        let now = Date()
        let title: String
        let detectedApp: String?
        let calTitle: String?
        let attendees: [String]
        let meetingURL: String?

        if let detected {
            title = detected.title
            detectedApp = detected.appName
            calTitle = detected.calendarEventTitle
            attendees = detected.attendees
            meetingURL = detected.meetingURL
        } else if let calendarCandidate {
            title = calendarCandidate.title
            detectedApp = MeetingAppCatalog.platformName(fromURL: calendarCandidate.meetingURL)
            calTitle = calendarCandidate.title
            attendees = calendarCandidate.attendees
            meetingURL = calendarCandidate.meetingURL
        } else {
            title = Self.defaultMeetingTitle(for: now)
            detectedApp = nil
            calTitle = nil
            attendees = []
            meetingURL = nil
        }

        activeTitle = title
        activeNotes = ""
        detectedMeeting = nil
        lastRealDetectionAt = nil

        let record = MeetingRecord(
            title: title,
            startedAt: now,
            notes: activeNotes,
            detectedApp: detectedApp,
            calendarEventTitle: calTitle,
            attendees: attendees,
            meetingURL: meetingURL,
            isUnread: true
        )
        beginSession(with: record)
    }

    public func resumeSavedMeeting(_ existing: MeetingRecord) {
        guard !isRecording, !isStartingSession, activeSession == nil else {
            openMainWindow(selectLive: true)
            return
        }

        errorMessage = nil
        warningMessage = nil
        volatileYou = ""
        volatileOthers = ""
        activeTitle = existing.title
        activeNotes = existing.notes
        activeFileURL = existing.fileURL
        liveSegments = existing.chronologicalSegments
        elapsedSeconds = existing.durationSeconds
        detectedMeeting = nil
        lastRealDetectionAt = nil

        beginSession(with: existing)
    }

    private func beginSession(with record: MeetingRecord) {
        activeRecordingID = record.id
        selectedMeetingID = record.id
        isPaused = false
        isBubbleTemporarilyHidden = false

        if openAppWindowOnRecord {
            openMainWindow(selectLive: true)
        }
        // Show the compact floating bubble only when the main app window isn't open.
        if showFloatingBubbleWhileRecording && !isMainWindowVisible {
            setFloatingMode(.recordingBubble)
        } else {
            setFloatingMode(.hidden)
        }

        let session = RecordingSession(
            record: record,
            store: store,
            voiceprintStore: voiceprintStore,
            meetingVoiceStore: meetingVoiceStore,
            enableDiarization: enableSpeakerDiarization,
            diarizeMicrophone: diarizeMicrophone,
            diarizationSensitivity: diarizationSensitivity,
            cancelSpeakerEcho: cancelSpeakerEcho,
            callbacks: RecordingSession.Callbacks(
                onSegmentsChanged: { [weak self] segments in
                    self?.liveSegments = segments
                },
                onVolatileChanged: { [weak self] you, others in
                    self?.volatileYou = you
                    self?.volatileOthers = others
                },
                onLevelsChanged: { [weak self] mic, sys in
                    self?.micLevel = mic
                    self?.systemLevel = sys
                },
                onElapsedChanged: { [weak self] elapsed in
                    self?.elapsedSeconds = elapsed
                },
                onPausedChanged: { [weak self] paused in
                    self?.isPaused = paused
                },
                onStatusMessage: { [weak self] message in
                    self?.statusMessage = message
                },
                onWarningMessage: { [weak self] warning in
                    self?.warningMessage = warning
                },
                onSaved: { [weak self] savedRecord in
                    self?.activeFileURL = savedRecord.fileURL
                    self?.upsertSavedMeeting(savedRecord)
                }
            )
        )

        self.activeSession = session
        startMeetingEndTimer()
        self.isStartingSession = true
        self.stopRequestedDuringStart = false

        Task {
            do {
                try await session.start()
                self.isStartingSession = false
                if self.stopRequestedDuringStart {
                    self.stopRequestedDuringStart = false
                    await self.finishAndTeardown(session: session)
                    return
                }
                self.isRecording = true
                self.isPaused = false
                self.isSystemAudioActive = session.isSystemAudioActive
                self.hasMicrophonePermission = MicrophoneCapture.hasPermission
            } catch {
                self.isStartingSession = false
                self.stopRequestedDuringStart = false
                self.isRecording = false
                self.isPaused = false
                self.activeRecordingID = nil
                self.activeSession = nil
                self.stopMeetingEndTimer()
                self.statusMessage = nil
                self.errorMessage = error.localizedDescription
                self.hasMicrophonePermission = MicrophoneCapture.hasPermission
                self.setFloatingMode(.hidden)
                self.openMainWindow()
                logger.error("Failed to start recording: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func togglePauseRecording() {
        guard let session = activeSession, isRecording, !isStartingSession else { return }
        session.updateTitle(activeTitle)
        session.updateNotes(activeNotes)

        Task {
            if session.isPaused {
                do {
                    try await session.resume()
                    self.isSystemAudioActive = session.isSystemAudioActive
                } catch {
                    self.errorMessage = error.localizedDescription
                    logger.error("Failed to resume recording: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                await session.pause()
            }
        }
    }

    public func stopRecording() {
        if isStartingSession {
            stopRequestedDuringStart = true
            return
        }
        guard let session = activeSession, !isStopping else { return }
        isStopping = true
        Task {
            await finishAndTeardown(session: session)
        }
    }

    public func stopRecordingAndWait() async {
        while isStartingSession {
            stopRequestedDuringStart = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        // A stop already in progress finishes the teardown; wait for it instead of starting another.
        while isStopping {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let session = activeSession else { return }
        isStopping = true
        await finishAndTeardown(session: session)
    }

    private func finishAndTeardown(session: RecordingSession) async {
        isStopping = true
        defer { isStopping = false }
        // Drop the countdown pill right away; its Keep recording button does nothing while saving.
        if floatingMode == .meetingEnding { setFloatingMode(.hidden) }
        stopMeetingEndTimer()
        meetingEndSecondsLeft = nil
        session.updateTitle(activeTitle)
        session.updateNotes(activeNotes)

        let finalRecord = await session.stop()
        // The session saved the voices on stop; drop any stale copy so the next read loads them.
        voicesByMeeting[finalRecord.id] = nil
        self.isRecording = false
        self.isPaused = false
        self.isSystemAudioActive = false
        self.activeSession = nil
        self.activeRecordingID = nil
        self.activeFileURL = finalRecord.fileURL
        self.upsertSavedMeeting(finalRecord)
        self.selectedMeetingID = finalRecord.id
        self.stopMeetingEndTimer()
        self.meetingEndSecondsLeft = nil
        self.setFloatingMode(.hidden)
        self.detector?.pollNow()
    }

    // MARK: - Auto-stop when the meeting ends

    private func startMeetingEndTimer() {
        meetingEndTimer?.invalidate()
        meetingEndWatcher = MeetingEndWatcher()
        isReadingAudioProcesses = false
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.meetingEndTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meetingEndTimer = timer
    }

    private func stopMeetingEndTimer() {
        meetingEndTimer?.invalidate()
        meetingEndTimer = nil
        isReadingAudioProcesses = false
    }

    private func meetingEndTick() {
        guard activeSession != nil, isRecording, !isStopping else { return }
        guard autoStopOnMeetingEnd else {
            clearMeetingEndCountdown()
            return
        }
        // Skip this tick if the previous read is still running.
        guard !isReadingAudioProcesses else { return }
        isReadingAudioProcesses = true
        let session = activeSession
        Task { [weak self] in
            let apps = await Task.detached {
                MeetingDetector.meetingAppsUsingMic(MeetingDetector.activeAudioProcesses())
            }.value
            self?.applyMeetingEndReading(apps, for: session)
        }
    }

    private func applyMeetingEndReading(_ apps: Set<String>, for session: RecordingSession?) {
        isReadingAudioProcesses = false
        // Ignore results that arrive after the session ended or was replaced.
        guard let session, session === activeSession, isRecording, !isStopping, autoStopOnMeetingEnd else { return }
        switch meetingEndWatcher.update(activeApps: apps, now: Date()) {
        case .keepGoing:
            clearMeetingEndCountdown()
        case .countdown(let secondsLeft):
            meetingEndSecondsLeft = secondsLeft
            if floatingMode != .meetingEnding {
                setFloatingMode(.meetingEnding)
            }
        case .stop:
            stopMeetingEndTimer()
            meetingEndSecondsLeft = nil
            stopRecording()
        }
    }

    private func clearMeetingEndCountdown() {
        guard meetingEndSecondsLeft != nil else { return }
        meetingEndSecondsLeft = nil
        updateFloatingBubbleVisibility()
    }

    public func keepRecordingAfterMeetingEnd() {
        meetingEndWatcher.keepRecording()
        clearMeetingEndCountdown()
    }

    public func stopAfterMeetingEnd() {
        stopMeetingEndTimer()
        meetingEndSecondsLeft = nil
        stopRecording()
    }

    public func updateActiveTitle(_ newTitle: String) {
        activeTitle = newTitle
        activeSession?.updateTitle(newTitle)
    }

    public func updateActiveNotes(_ newNotes: String) {
        activeNotes = newNotes
        activeSession?.updateNotes(newNotes)
    }

    // MARK: - Floating Prompt & Controls

    public func dismissDetectedMeeting() {
        if let meeting = detectedMeeting, meeting.reason != .manualTest {
            detector?.snooze(meeting)
        }
        lastRealDetectionAt = nil
        detectedMeeting = nil
        setFloatingMode(.hidden)
    }

    public func simulateMeetingDetection() {
        let fake = DetectedMeeting(
            id: "test:\(UUID().uuidString)",
            title: "Product Sync",
            subtitle: "Zoom mic active",
            reason: .manualTest,
            appName: "Zoom",
            appBundleID: "us.zoom.xos",
            calendarEventTitle: "Product Sync",
            attendees: ["Alex", "Jordan"]
        )
        detectedMeeting = fake
        setFloatingMode(.prompt(fake))
    }

    // MARK: - Speaker Voiceprints & Renaming

    /// Collects every known person name from saved voiceprints, the given meeting's attendees/segments,
    /// and any other saved meetings (excluding generic "Others" and "Speaker N" placeholders).
    public func knownSpeakerNames(prioritizing record: MeetingRecord? = nil) -> [String] {
        var seenLower: Set<String> = []
        var result: [String] = []

        func add(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let lower = trimmed.lowercased()
            guard lower != "others", !Self.isGenericSpeakerPlaceholder(trimmed) else { return }
            if seenLower.insert(lower).inserted {
                result.append(trimmed)
            }
        }

        // Prioritize people already in the current meeting first
        if let record {
            for seg in record.segments {
                add(seg.displaySpeakerName)
            }
            for attendee in record.attendees {
                add(attendee)
            }
        }
        // Then saved voiceprints and "You"
        add("You")
        for vp in savedVoiceprints {
            add(vp.name)
        }
        // Then any renamed speakers from past meetings on disk
        for meeting in savedMeetings {
            for seg in meeting.segments {
                add(seg.displaySpeakerName)
            }
        }
        return result
    }

    private static func isGenericSpeakerPlaceholder(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasPrefix("speaker ") else { return false }
        let suffix = lower.dropFirst("speaker ".count)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }

    public func reloadVoiceprints() {
        savedVoiceprints = voiceprintStore.loadAll()
    }

    public func deleteVoiceprint(id: String) {
        try? voiceprintStore.delete(id: id)
        reloadVoiceprints()
    }

    public func hasVoiceEmbedding(meetingID: UUID?, groupKey: String) -> Bool {
        if let activeID = activeRecordingID, activeID == meetingID {
            return enableSpeakerDiarization
        }
        guard let meetingID else { return false }
        return voices(forMeeting: meetingID)[groupKey] != nil
    }

    private func voices(forMeeting meetingID: UUID) -> [String: MeetingVoice] {
        if let cached = voicesByMeeting[meetingID] { return cached }
        let loaded = meetingVoiceStore.load(meetingID)
        voicesByMeeting[meetingID] = loaded
        return loaded
    }

    public func renameLiveSpeaker(groupKey: String, to newName: String, rememberVoice: Bool) {
        guard let session = activeSession else { return }
        Task {
            await session.renameSpeaker(groupKey: groupKey, to: newName, rememberVoice: rememberVoice)
            if rememberVoice {
                self.reloadVoiceprints()
            }
        }
    }

    public func renameSpeaker(
        inMeetingID meetingID: UUID,
        groupKey: String,
        to newName: String,
        rememberVoice: Bool
    ) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var latest = savedMeetings.first(where: { $0.id == meetingID }) else { return }

        for i in latest.segments.indices {
            if latest.segments[i].speakerGroupKey == groupKey || latest.segments[i].displaySpeakerName == groupKey {
                latest.segments[i].speakerName = trimmed
                latest.segments[i].speakerID = trimmed
            }
        }
        saveEditedMeeting(latest)

        if rememberVoice, var voice = voices(forMeeting: meetingID)[groupKey] {
            if let learned = try? voiceprintStore.learn(
                name: trimmed,
                embedding: voice.embedding,
                correcting: voice.matchedVoiceprintID
            ) {
                // Renaming this speaker again should correct the voice just learned, not the old match.
                voice.matchedVoiceprintID = learned.id
            }
            if let all = try? meetingVoiceStore.merge([trimmed: voice], into: meetingID) {
                voicesByMeeting[meetingID] = all
            }
            reloadVoiceprints()
        }
    }

    public func updateTitleAndNotes(forMeetingID meetingID: UUID, title: String, notes: String) {
        guard var latest = savedMeetings.first(where: { $0.id == meetingID }) else { return }
        guard latest.title != title || latest.notes != notes else { return }
        latest.title = title
        latest.notes = notes
        saveEditedMeeting(latest)
    }

    // MARK: - Storage & Library

    public func reloadSavedMeetings() {
        do {
            savedMeetings = try store.loadAll()
        } catch {
            logger.error("Failed to load transcripts: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func upsertSavedMeeting(_ record: MeetingRecord) {
        if let index = savedMeetings.firstIndex(where: { $0.id == record.id }) {
            savedMeetings[index] = record
        } else {
            savedMeetings.insert(record, at: 0)
        }
    }

    public func saveEditedMeeting(_ record: MeetingRecord) {
        do {
            let url = try store.save(record)
            var updated = record
            updated.fileURL = url
            upsertSavedMeeting(updated)
        } catch {
            errorMessage = "Could not save changes: \(error.localizedDescription)"
        }
    }

    public func toggleUnread(_ record: MeetingRecord) {
        var updated = record
        updated.isUnread.toggle()
        saveEditedMeeting(updated)
    }

    public func markRead(_ record: MeetingRecord) {
        guard record.isUnread else { return }
        var updated = record
        updated.isUnread = false
        saveEditedMeeting(updated)
    }

    /// Saves a pasted note image for a meeting and returns its relative path, or nil on failure.
    public func saveNoteImage(_ png: Data, meetingID: UUID) -> String? {
        do {
            return try store.saveAttachment(pngData: png, meetingID: meetingID)
        } catch {
            errorMessage = "Could not save image: \(error.localizedDescription)"
            return nil
        }
    }

    /// Clears out pasted images no note links to, such as ones pasted and then undone. Runs only at
    /// launch: during a session, undo and redo can still bring an unlinked image back. The age
    /// cutoff spares anything pasted moments ago by a copy that was still running.
    private func pruneUnlinkedNoteImages() {
        let store = store
        Task.detached(priority: .utility) {
            store.pruneUnlinkedAttachments(olderThan: Date().addingTimeInterval(-10 * 60))
        }
    }

    public func deleteMeeting(_ record: MeetingRecord) {
        do {
            try store.delete(record)
            store.deleteAttachments(for: record.id, keeping: savedMeetings)
            meetingVoiceStore.delete(record.id)
            voicesByMeeting[record.id] = nil
            savedMeetings.removeAll { $0.id == record.id }
            if selectedMeetingID == record.id {
                selectedMeetingID = savedMeetings.first?.id
            }
        } catch {
            errorMessage = "Could not delete transcript: \(error.localizedDescription)"
        }
    }

    public func openTranscriptsFolder() {
        try? store.ensureDirectoryExists()
        NSWorkspace.shared.open(storageDirectory)
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Puts the note's full local path on the clipboard, e.g. to hand the file to another tool.
    public func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    public func chooseStorageFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose folder"
        panel.directoryURL = storageDirectory
        if panel.runModal() == .OK, let selected = panel.url {
            storageDirectory = selected
        }
    }

    // MARK: - Auto-Updates (GitHub Releases)

    private func scheduleUpdateChecks() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.checkForUpdates(userInitiated: false)
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.checkForUpdates(userInitiated: false)
            }
        }
    }

    public func checkForUpdates(userInitiated: Bool) async {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        if userInitiated {
            updateStatusMessage = "Checking GitHub..."
        }

        let outcome = await updateChecker.checkForUpdate()
        isCheckingForUpdates = false

        switch outcome {
        case .updateAvailable(let release):
            availableUpdate = release
            updateStatusMessage = "Oatnote \(release.tagName) is available."

            let dismissedTag = defaults.string(forKey: "oatnote.dismissedUpdateTag")
            if userInitiated || (dismissedTag != release.tagName && !isRecording) {
                presentUpdatePrompt(for: release)
            }

        case .upToDate(let current):
            availableUpdate = nil
            updateStatusMessage = "You're up to date (v\(current.description))."
            if userInitiated {
                presentUpToDateAlert(version: current.description)
            }

        case .failed(let message):
            if userInitiated {
                updateStatusMessage = message
                presentUpdateErrorAlert(message: message)
            } else {
                logger.debug("Background update check skipped: \(message, privacy: .public)")
            }
        }
    }

    public func installAvailableUpdate() {
        guard let release = availableUpdate, !isInstallingUpdate else { return }
        guard !isRecording else {
            updateStatusMessage = "Stop your active recording before updating."
            return
        }

        isInstallingUpdate = true
        updateStatusMessage = "Downloading Oatnote \(release.tagName)..."

        Task {
            do {
                try await updateChecker.downloadAndInstall(release: release)
                NSApplication.shared.terminate(nil)
            } catch {
                self.isInstallingUpdate = false
                self.updateStatusMessage = "Opening release page: \(error.localizedDescription)"
                NSWorkspace.shared.open(release.htmlURL)
            }
        }
    }

    public func dismissAvailableUpdate() {
        if let release = availableUpdate {
            defaults.set(release.tagName, forKey: "oatnote.dismissedUpdateTag")
        }
        availableUpdate = nil
    }

    public func openReleasePage(_ release: AppRelease) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    private func presentUpdatePrompt(for release: AppRelease) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Oatnote \(release.tagName) is available"
        var detail = "You're currently running v\(currentVersionString)."
        if !release.notes.isEmpty {
            let preview = release.notes.prefix(320)
            detail += "\n\n\(preview)"
        }
        alert.informativeText = detail
        alert.addButton(withTitle: "Update and Relaunch")
        alert.addButton(withTitle: "Release Notes")
        alert.addButton(withTitle: "Later")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            installAvailableUpdate()
        case .alertSecondButtonReturn:
            openReleasePage(release)
        default:
            defaults.set(release.tagName, forKey: "oatnote.dismissedUpdateTag")
        }
    }

    private func presentUpToDateAlert(version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Oatnote is up to date"
        alert.informativeText = "Oatnote v\(version) is the latest version."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func presentUpdateErrorAlert(message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not check for updates"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Releases")
        if alert.runModal() == .alertSecondButtonReturn,
           let url = URL(string: "https://github.com/richardye101/oatnote/releases") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Permissions

    public func refreshPermissions() {
        hasMicrophonePermission = MicrophoneCapture.hasPermission
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            errorMessage = nil
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            errorMessage = "Could not update Launch at login: \(error.localizedDescription)"
            logger.error("Launch at login update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func requestMicrophonePermission() {
        Task {
            let granted = await MicrophoneCapture.requestPermission()
            self.hasMicrophonePermission = granted
            if !granted {
                openPrivacySettings(anchor: "Privacy_Microphone")
            }
        }
    }

    public func openSystemAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func defaultMeetingTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        return "Meeting (\(formatter.string(from: date)))"
    }
}
