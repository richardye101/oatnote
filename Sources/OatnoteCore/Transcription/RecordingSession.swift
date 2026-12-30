import AVFoundation
import Foundation
import OSLog

/// Coordinates dual-track audio capture (Mic + System Audio Tap), parallel on-device transcription,
/// local neural speaker diarization across both tracks, pause/resume, live telemetry, and Markdown saving.
@MainActor
public final class RecordingSession {
    public struct Callbacks {
        public var onSegmentsChanged: ([TranscriptSegment]) -> Void
        public var onVolatileChanged: (String, String) -> Void
        public var onLevelsChanged: (Float, Float) -> Void
        public var onElapsedChanged: (TimeInterval) -> Void
        public var onPausedChanged: (Bool) -> Void
        public var onStatusMessage: (String?) -> Void
        public var onWarningMessage: (String?) -> Void
        public var onSaved: (MeetingRecord) -> Void

        public init(
            onSegmentsChanged: @escaping ([TranscriptSegment]) -> Void = { _ in },
            onVolatileChanged: @escaping (String, String) -> Void = { _, _ in },
            onLevelsChanged: @escaping (Float, Float) -> Void = { _, _ in },
            onElapsedChanged: @escaping (TimeInterval) -> Void = { _ in },
            onPausedChanged: @escaping (Bool) -> Void = { _ in },
            onStatusMessage: @escaping (String?) -> Void = { _ in },
            onWarningMessage: @escaping (String?) -> Void = { _ in },
            onSaved: @escaping (MeetingRecord) -> Void = { _ in }
        ) {
            self.onSegmentsChanged = onSegmentsChanged
            self.onVolatileChanged = onVolatileChanged
            self.onLevelsChanged = onLevelsChanged
            self.onElapsedChanged = onElapsedChanged
            self.onPausedChanged = onPausedChanged
            self.onStatusMessage = onStatusMessage
            self.onWarningMessage = onWarningMessage
            self.onSaved = onSaved
        }
    }

    private let logger = Logger(subsystem: "com.oatnote.app", category: "RecordingSession")
    private let store: TranscriptStore
    private let voiceprintStore: VoiceprintStore
    private let meetingVoiceStore: MeetingVoiceStore?
    private let enableDiarization: Bool
    private let diarizeMicrophone: Bool
    private let diarizationSensitivity: DiarizationSensitivity
    private let callbacks: Callbacks

    private let micCapture: MicrophoneCapture
    private let cancelSpeakerEcho: Bool
    /// Removes call audio echoing into the raw mic. Made fresh each time capture starts.
    private var echoSuppressor: LiveEchoSuppressor?
    private let systemCapture = SystemAudioTapCapture()
    private var micTranscriber = LocalTranscriber(speaker: .you)
    private var systemTranscriber = LocalTranscriber(speaker: .others)
    private let speakerDiarizer: LocalSpeakerDiarizer

    public private(set) var record: MeetingRecord
    public private(set) var isRecording = false
    public private(set) var isPaused = false
    public private(set) var isSystemAudioActive = false

    private var accumulatedDuration: TimeInterval
    private var segmentStartedAt: Date?
    private var latestSpansByTrack: [TranscriptTrack: [DiarizedSpan]] = [.you: [], .others: []]
    /// Names you gave, keyed by track and voice (see `renameKey`).
    private var manualRenames: [String: String] = [:]

    private static func renameKey(_ track: TranscriptTrack, _ speakerID: String) -> String {
        "\(track.rawValue)|\(speakerID)"
    }

    private func manualName(_ track: TranscriptTrack, _ speakerID: String) -> String? {
        manualRenames[Self.renameKey(track, speakerID)]
    }
    private var volatileYou = ""
    private var volatileOthers = ""
    private var micLevel: Float = 0
    private var systemLevel: Float = 0
    private var tickTimer: Timer?
    private var autosaveCounter = 0

    public init(
        record: MeetingRecord,
        store: TranscriptStore,
        voiceprintStore: VoiceprintStore,
        meetingVoiceStore: MeetingVoiceStore? = nil,
        enableDiarization: Bool = true,
        diarizeMicrophone: Bool = true,
        diarizationSensitivity: DiarizationSensitivity = .balanced,
        cancelSpeakerEcho: Bool = true,
        callbacks: Callbacks
    ) {
        self.micCapture = MicrophoneCapture(echoCancellation: cancelSpeakerEcho)
        self.cancelSpeakerEcho = cancelSpeakerEcho
        self.record = record
        self.accumulatedDuration = max(0, record.durationSeconds)
        self.store = store
        self.voiceprintStore = voiceprintStore
        self.meetingVoiceStore = meetingVoiceStore
        self.enableDiarization = enableDiarization
        self.diarizeMicrophone = diarizeMicrophone
        self.diarizationSensitivity = diarizationSensitivity
        self.speakerDiarizer = LocalSpeakerDiarizer(voiceprintStore: voiceprintStore)
        self.callbacks = callbacks
    }

    public func updateTitle(_ title: String) {
        record.title = title
    }

    public func updateNotes(_ notes: String) {
        record.notes = notes
    }

    /// Renames one voice on one track. The diarizer's own speaker is left as it is, because the same
    /// voice can be heard on the other track, where the name must not change.
    public func renameSpeaker(track: TranscriptTrack, groupKey: String, to newName: String, rememberVoice: Bool) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        manualRenames[Self.renameKey(track, groupKey)] = trimmed

        let before = record.segments
        record.segments = SpeakerRename.renaming(record.segments, track: track, groupKey: groupKey, to: trimmed)
        if record.segments != before {
            callbacks.onSegmentsChanged(record.chronologicalSegments)
            persistSilently()
        }

        if rememberVoice, let voice = await speakerDiarizer.voice(forSpeakerID: groupKey) {
            _ = try? voiceprintStore.learn(
                name: trimmed,
                embedding: voice.embedding,
                correcting: voice.matchedVoiceprintID
            )
        }
        persistVoices()
    }

    /// Every speaker heard so far, keyed by speaker ID, current name, and the name each transcript
    /// line shows (which is how lines are grouped once the meeting is reopened from Markdown).
    public func capturedVoices() async -> [String: MeetingVoice] {
        var voices = await speakerDiarizer.allVoices()
        for segment in record.segments {
            if let id = segment.speakerID, let voice = voices[id] {
                voices[segment.displaySpeakerName] = voice
            }
        }
        return voices
    }

    /// Saves the speakers' voices next to the meeting, so renaming them later can still teach Oatnote.
    private func persistVoices() {
        guard enableDiarization, let meetingVoiceStore else { return }
        let meetingID = record.id
        Task { [weak self] in
            guard let voices = await self?.capturedVoices(), !voices.isEmpty else { return }
            do {
                try meetingVoiceStore.merge(voices, into: meetingID)
            } catch {
                self?.logger.warning("Could not save meeting voices: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func start() async throws {
        guard !isRecording else { return }

        callbacks.onStatusMessage("Checking microphone access...")
        let micGranted = await MicrophoneCapture.requestPermission()
        guard micGranted else {
            throw MicrophoneCaptureError.permissionDenied
        }

        let fileURL = try store.save(record)
        record.fileURL = fileURL
        callbacks.onSaved(record)
        callbacks.onSegmentsChanged(record.chronologicalSegments)
        callbacks.onElapsedChanged(accumulatedDuration)

        try await startCapturePipeline()

        isRecording = true
        isPaused = false
        callbacks.onPausedChanged(false)
        callbacks.onStatusMessage(nil)
        startTickTimer()
    }

    public func pause() async {
        guard isRecording, !isPaused else { return }

        tickTimer?.invalidate()
        tickTimer = nil

        if let started = segmentStartedAt {
            accumulatedDuration += max(0, Date().timeIntervalSince(started))
            segmentStartedAt = nil
        }
        record.durationSeconds = accumulatedDuration

        isPaused = true
        callbacks.onPausedChanged(true)
        callbacks.onStatusMessage("Pausing...")

        await stopCapturePipelineAndFlush()

        micLevel = 0
        systemLevel = 0
        callbacks.onLevelsChanged(0, 0)
        callbacks.onElapsedChanged(accumulatedDuration)
        persistSilently()
        callbacks.onStatusMessage(nil)
    }

    public func resume() async throws {
        guard isRecording, isPaused else { return }

        callbacks.onStatusMessage("Resuming...")
        try await startCapturePipeline()

        isPaused = false
        callbacks.onPausedChanged(false)
        callbacks.onStatusMessage(nil)
        startTickTimer()
    }

    public func stop() async -> MeetingRecord {
        guard isRecording else { return record }
        isRecording = false

        tickTimer?.invalidate()
        tickTimer = nil

        callbacks.onStatusMessage("Finishing transcription and saving...")

        if let started = segmentStartedAt {
            accumulatedDuration += max(0, Date().timeIntervalSince(started))
            segmentStartedAt = nil
        }

        if !isPaused {
            await stopCapturePipelineAndFlush()
        }

        if shouldDiarize(.others) {
            record.segments = SpeakerFill.fillingUnidentified(record.segments)
        }

        isPaused = false
        callbacks.onPausedChanged(false)

        record.endedAt = Date()
        record.durationSeconds = accumulatedDuration

        callbacks.onVolatileChanged("", "")
        callbacks.onLevelsChanged(0, 0)
        callbacks.onSegmentsChanged(record.chronologicalSegments)

        persistSilently()
        if enableDiarization, let meetingVoiceStore {
            let voices = await capturedVoices()
            if !voices.isEmpty {
                _ = try? meetingVoiceStore.merge(voices, into: record.id)
            }
        }
        callbacks.onStatusMessage(nil)
        return record
    }

    // MARK: - Capture Pipeline Helpers

    private func shouldDiarize(_ track: TranscriptTrack) -> Bool {
        guard enableDiarization else { return false }
        return track == .others || diarizeMicrophone
    }

    private func startCapturePipeline() async throws {
        callbacks.onStatusMessage("Starting on-device speech engine...")

        let now = Date()
        let offsetBase = accumulatedDuration
        micTranscriber = LocalTranscriber(speaker: .you)
        systemTranscriber = LocalTranscriber(speaker: .others)

        if enableDiarization {
            let diarizer = self.speakerDiarizer
            let sensitivity = self.diarizationSensitivity
            Task { [weak self] in
                await diarizer.prepare(
                    startingOffset: offsetBase,
                    sensitivity: sensitivity,
                    onStatus: { [weak self] status in
                        Task { @MainActor in
                            self?.callbacks.onStatusMessage(status)
                        }
                    },
                    onSpansUpdated: { [weak self] track, spans in
                        Task { @MainActor in
                            self?.applyDiarizedSpans(spans, for: track)
                        }
                    }
                )
            }
        }

        // Start Mic transcriber
        try await micTranscriber.start(sessionStartDate: now, offsetBase: offsetBase) { [weak self] update in
            Task { @MainActor in
                self?.handleUpdate(update)
            }
        }

        // Start Mic capture (+ neural diarization when enabled). On speakers, the raw mic goes
        // through the echo suppressor first so call audio is not transcribed a second time as "You".
        let micTranscriberRef = self.micTranscriber
        let diarizerRef = self.speakerDiarizer
        let diarizeMicOn = self.shouldDiarize(.you)
        let suppressor = LiveEchoSuppressor { buffer in
            micTranscriberRef.appendAudioBuffer(buffer)
            if diarizeMicOn {
                diarizerRef.enqueueAudioBuffer(buffer, track: .you)
            }
        }
        echoSuppressor = suppressor
        let micCaptureRef = self.micCapture
        let suppressEcho = cancelSpeakerEcho
        try micCapture.start { [weak self] buffer in
            suppressor.pushMicrophone(buffer, enabled: suppressEcho && micCaptureRef.mayHearSpeakers)
            let level = AudioLevelMeter.normalizedLevel(from: buffer)
            Task { @MainActor in
                self?.micLevel = level
            }
        }

        // Start System Audio Tap (+ neural diarization when enabled)
        do {
            try await systemTranscriber.start(sessionStartDate: now, offsetBase: offsetBase) { [weak self] update in
                Task { @MainActor in
                    self?.handleUpdate(update)
                }
            }

            let systemTranscriberRef = self.systemTranscriber
            let diarizeSysOn = self.shouldDiarize(.others)
            try systemCapture.start { [weak self] buffer in
                systemTranscriberRef.appendAudioBuffer(buffer)
                suppressor.pushReference(buffer)
                if diarizeSysOn {
                    diarizerRef.enqueueAudioBuffer(buffer, track: .others)
                }
                let level = AudioLevelMeter.normalizedLevel(from: buffer)
                Task { @MainActor in
                    self?.systemLevel = level
                }
            }
            isSystemAudioActive = true
            callbacks.onWarningMessage(nil)
        } catch {
            isSystemAudioActive = false
            await systemTranscriber.stop()
            logger.warning("System audio tap unavailable, continuing with mic only: \(error.localizedDescription, privacy: .public)")
            callbacks.onWarningMessage(
                "Recording microphone only. Grant System Audio Recording access in System Settings to also capture call audio."
            )
        }

        segmentStartedAt = Date()
    }

    private func stopCapturePipelineAndFlush() async {
        micCapture.stop()
        systemCapture.stop()
        echoSuppressor?.flush()
        echoSuppressor = nil

        await micTranscriber.stop()
        if isSystemAudioActive {
            await systemTranscriber.stop()
        }

        if enableDiarization {
            await speakerDiarizer.flush(nextOffset: accumulatedDuration)
            if shouldDiarize(.you) {
                let micSpans = await speakerDiarizer.currentSpans(for: .you)
                applyDiarizedSpans(micSpans, for: .you)
            }
            if isSystemAudioActive && shouldDiarize(.others) {
                let sysSpans = await speakerDiarizer.currentSpans(for: .others)
                applyDiarizedSpans(sysSpans, for: .others)
            }
        }

        let finalOffset = accumulatedDuration
        if !volatileYou.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matched = shouldDiarize(.you)
                ? SpeakerAlignment.match(
                    startOffset: max(0, finalOffset - 2),
                    endOffset: finalOffset,
                    spans: latestSpansByTrack[.you] ?? []
                )
                : nil
            let resolvedName = matched.map { manualName(.you, $0.speakerID) ?? $0.displayName }
            record.segments.append(
                TranscriptSegment(
                    speaker: .you,
                    speakerID: matched?.speakerID,
                    speakerName: resolvedName,
                    text: volatileYou.trimmingCharacters(in: .whitespacesAndNewlines),
                    startOffset: finalOffset,
                    endOffset: finalOffset
                )
            )
            volatileYou = ""
        }
        if !volatileOthers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matched = shouldDiarize(.others)
                ? SpeakerAlignment.match(
                    startOffset: max(0, finalOffset - 2),
                    endOffset: finalOffset,
                    spans: latestSpansByTrack[.others] ?? []
                )
                : nil
            let resolvedName = matched.map { manualName(.others, $0.speakerID) ?? $0.displayName }
            record.segments.append(
                TranscriptSegment(
                    speaker: .others,
                    speakerID: matched?.speakerID,
                    speakerName: resolvedName,
                    text: volatileOthers.trimmingCharacters(in: .whitespacesAndNewlines),
                    startOffset: finalOffset,
                    endOffset: finalOffset
                )
            )
            volatileOthers = ""
        }

        if isSystemAudioActive {
            record.segments = EchoFilter.removingEchoes(from: record.segments)
        }

        callbacks.onVolatileChanged("", "")
        callbacks.onSegmentsChanged(record.chronologicalSegments)
    }

    private func applyDiarizedSpans(_ spans: [DiarizedSpan], for track: TranscriptTrack) {
        latestSpansByTrack[track] = spans
        guard !spans.isEmpty, shouldDiarize(track) else { return }

        var updatedAny = false
        for idx in record.segments.indices where record.segments[idx].speaker == track {
            if let existingKey = record.segments[idx].speakerID, manualName(track, existingKey) != nil {
                continue
            }
            if let match = SpeakerAlignment.match(
                startOffset: record.segments[idx].startOffset,
                endOffset: record.segments[idx].endOffset,
                spans: spans
            ) {
                let name = manualName(track, match.speakerID) ?? match.displayName
                if record.segments[idx].speakerID != match.speakerID || record.segments[idx].speakerName != name {
                    record.segments[idx].speakerID = match.speakerID
                    record.segments[idx].speakerName = name
                    updatedAny = true
                }
            }
        }

        if updatedAny {
            callbacks.onSegmentsChanged(record.chronologicalSegments)
            persistSilently()
        }
    }

    private func startTickTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onTick()
            }
        }
    }

    private func onTick() {
        let currentSegment = segmentStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        let elapsed = accumulatedDuration + currentSegment
        record.durationSeconds = elapsed
        callbacks.onElapsedChanged(elapsed)
        callbacks.onLevelsChanged(micLevel, isSystemAudioActive ? systemLevel : 0)

        micLevel *= 0.72
        systemLevel *= 0.72

        autosaveCounter += 1
        if autosaveCounter >= 67 {
            autosaveCounter = 0
            persistSilently()
            persistVoices()
        }
    }

    private func handleUpdate(_ update: TranscriptUpdate) {
        switch update {
        case .volatile(let speaker, let text):
            switch speaker {
            case .you: volatileYou = text
            case .others: volatileOthers = text
            }
            callbacks.onVolatileChanged(displayedVolatileYou, volatileOthers)
        case .finalized(var segment):
            if shouldDiarize(segment.speaker),
               let match = SpeakerAlignment.match(
                   startOffset: segment.startOffset,
                   endOffset: segment.endOffset,
                   spans: latestSpansByTrack[segment.speaker] ?? []
               ) {
                segment.speakerID = match.speakerID
                segment.speakerName = manualName(segment.speaker, match.speakerID) ?? match.displayName
            }
            if isSystemAudioActive, dropEchoes(around: segment) {
                return
            }
            record.segments.append(segment)
            callbacks.onSegmentsChanged(record.chronologicalSegments)
            persistSilently()
        case .status(let message):
            callbacks.onStatusMessage(message)
        }
    }

    /// The mic's live preview, blank while it only repeats the call coming out of the speakers.
    private var displayedVolatileYou: String {
        guard isSystemAudioActive, !volatileYou.isEmpty else { return volatileYou }
        let recentStart = record.durationSeconds - 8
        let recentSystem = record.segments
            .filter { $0.speaker == .others && $0.endOffset >= recentStart }
            .map(\.text)
        return EchoFilter.isEcho(text: volatileYou, of: [volatileOthers] + recentSystem) ? "" : volatileYou
    }

    /// Without headphones the mic also hears the call through the speakers. Returns true when
    /// `segment` is such an echo and should not be added. When a system line arrives after its
    /// echo was already added, the echo is removed instead.
    private func dropEchoes(around segment: TranscriptSegment) -> Bool {
        switch segment.speaker {
        case .you:
            if EchoFilter.isEcho(segment, of: record.segments.filter { $0.speaker == .others }) {
                logger.debug("Dropped mic echo of call audio at \(segment.startOffset, privacy: .public)s")
                return true
            }
        case .others:
            let system = record.segments.filter { $0.speaker == .others } + [segment]
            let before = record.segments.count
            record.segments.removeAll {
                $0.speaker == .you
                    && abs($0.startOffset - segment.startOffset) < 30
                    && EchoFilter.isEcho($0, of: system)
            }
            if record.segments.count != before {
                logger.debug("Removed \(before - self.record.segments.count, privacy: .public) mic echo line(s)")
            }
        }
        return false
    }

    private func persistSilently() {
        do {
            let url = try store.save(record)
            record.fileURL = url
            callbacks.onSaved(record)
        } catch {
            logger.error("Failed to persist transcript: \(error.localizedDescription, privacy: .public)")
        }
    }
}
