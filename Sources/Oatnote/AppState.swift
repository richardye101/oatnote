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
}

@MainActor
@Observable
public final class AppState {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "AppState")
    private let defaults = UserDefaults.standard

    public let store: TranscriptStore
    public let voiceprintStore: VoiceprintStore
    private var detector: MeetingDetector?
    private var activeSession: RecordingSession?

    // Floating bubble & main app window state
    public var floatingMode: FloatingWindowMode = .hidden
    public var selectedMeetingID: UUID?
    public var activeRecordingID: UUID?
    public var isMainWindowVisible = false {
        didSet { updateFloatingBubbleVisibility() }
    }
    public var isBubbleTemporarilyHidden = false {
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
    private var cachedEmbeddingsByMeeting: [UUID: [String: [Float]]] = [:]

    // Feedback banners
    public var statusMessage: String?
    public var warningMessage: String?
    public var errorMessage: String?

    // Permissions & login item
    public var hasMicrophonePermission = MicrophoneCapture.hasPermission
    public var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    // User settings
    public var storageDirectory: URL {
        didSet {
            defaults.set(storageDirectory.path, forKey: Keys.storagePath)
            try? store.setDirectory(storageDirectory)
            voiceprintStore.setDirectory(storageDirectory)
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

    public var onFloatingModeChanged: ((FloatingWindowMode) -> Void)?
    public var onOpenMainWindow: (() -> Void)?

    private enum Keys {
        static let storagePath = "oatnote.storagePath"
        static let detectMic = "oatnote.detectMic"
        static let detectBrowserMic = "oatnote.detectBrowserMic"
        static let openAppWindowOnRecord = "oatnote.openAppWindowOnRecord"
        static let showFloatingBubble = "oatnote.showFloatingBubble"
        static let enableSpeakerDiarization = "oatnote.enableSpeakerDiarization"
        static let diarizeMicrophone = "oatnote.diarizeMicrophone"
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

        let defaults = UserDefaults.standard
        self.detectMicrophoneApps = defaults.object(forKey: Keys.detectMic) as? Bool ?? true
        self.detectBrowserMicWithoutOutput = defaults.object(forKey: Keys.detectBrowserMic) as? Bool ?? false
        self.openAppWindowOnRecord = defaults.object(forKey: Keys.openAppWindowOnRecord) as? Bool ?? false
        self.showFloatingBubbleWhileRecording = defaults.object(forKey: Keys.showFloatingBubble) as? Bool ?? true
        self.enableSpeakerDiarization = defaults.object(forKey: Keys.enableSpeakerDiarization) as? Bool ?? true
        self.diarizeMicrophone = defaults.object(forKey: Keys.diarizeMicrophone) as? Bool ?? true

        try? store.ensureDirectoryExists()
        reloadSavedMeetings()
        reloadVoiceprints()
        setupDetector()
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
        let shouldShow = showFloatingBubbleWhileRecording && !isBubbleTemporarilyHidden && !isMainWindowVisible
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
            enableDiarization: enableSpeakerDiarization,
            diarizeMicrophone: diarizeMicrophone,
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
        guard let session = activeSession else { return }
        Task {
            await finishAndTeardown(session: session)
        }
    }

    public func stopRecordingAndWait() async {
        while isStartingSession {
            stopRequestedDuringStart = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let session = activeSession else { return }
        await finishAndTeardown(session: session)
    }

    private func finishAndTeardown(session: RecordingSession) async {
        session.updateTitle(activeTitle)
        session.updateNotes(activeNotes)

        let finalRecord = await session.stop()
        let embeddings = await session.capturedEmbeddings()
        if !embeddings.isEmpty {
            var keyed = embeddings
            for seg in finalRecord.segments {
                if let sid = seg.speakerID, let vec = embeddings[sid] {
                    keyed[seg.displaySpeakerName] = vec
                }
            }
            self.cachedEmbeddingsByMeeting[finalRecord.id] = keyed
        }
        self.isRecording = false
        self.isPaused = false
        self.isSystemAudioActive = false
        self.activeSession = nil
        self.activeRecordingID = nil
        self.activeFileURL = finalRecord.fileURL
        self.upsertSavedMeeting(finalRecord)
        self.selectedMeetingID = finalRecord.id
        self.setFloatingMode(.hidden)
        self.detector?.pollNow()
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
        guard let meetingID, let map = cachedEmbeddingsByMeeting[meetingID] else { return false }
        return map[groupKey] != nil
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

        if rememberVoice, let vec = cachedEmbeddingsByMeeting[meetingID]?[groupKey] {
            _ = try? voiceprintStore.upsert(name: trimmed, embedding: vec)
            cachedEmbeddingsByMeeting[meetingID]?[trimmed] = vec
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

    public func deleteMeeting(_ record: MeetingRecord) {
        do {
            try store.delete(record)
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
