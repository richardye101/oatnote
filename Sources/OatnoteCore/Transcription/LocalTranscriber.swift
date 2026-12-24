import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech

public enum LocalTranscriberError: LocalizedError {
    case speechTranscriberUnavailable
    case unsupportedLocale(String)
    case noCompatibleAudioFormat

    public var errorDescription: String? {
        switch self {
        case .speechTranscriberUnavailable:
            return "On-device SpeechTranscriber is not available on this Mac."
        case .unsupportedLocale(let id):
            return "On-device speech model is not supported for locale \(id)."
        case .noCompatibleAudioFormat:
            return "Could not determine a compatible audio format for on-device transcription."
        }
    }
}

public enum TranscriptUpdate: Sendable {
    case volatile(speaker: TranscriptTrack, text: String)
    case finalized(TranscriptSegment)
    case status(String)
}

/// Wraps Apple's macOS 26 on-device `SpeechAnalyzer` + `SpeechTranscriber` for continuous,
/// unlimited-duration local transcription of a single audio track ("You" or "Others").
public final class LocalTranscriber: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "LocalTranscriber")
    public let speaker: TranscriptTrack
    private let locale: Locale

    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var converter: PCMBufferConverter?

    /// The result's text, trimmed, or empty when it has no words. Near-silent audio (such as the
    /// mic after echo cancellation removes the call) can come back as a lone ".".
    public static func spokenText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains { $0.isLetter || $0.isNumber } ? text : ""
    }
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var sessionStartDate: Date = Date()
    private var isStopped = false

    public init(speaker: TranscriptTrack, locale: Locale = .current) {
        self.speaker = speaker
        self.locale = locale
    }

    public func start(
        sessionStartDate: Date,
        offsetBase: TimeInterval = 0,
        onUpdate: @escaping @Sendable (TranscriptUpdate) -> Void
    ) async throws {
        guard SpeechTranscriber.isAvailable else {
            throw LocalTranscriberError.speechTranscriberUnavailable
        }

        let resolvedLocale: Locale
        if let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            resolvedLocale = equivalent
        } else if let english = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) {
            resolvedLocale = english
        } else {
            throw LocalTranscriberError.unsupportedLocale(locale.identifier)
        }

        let transcriber = SpeechTranscriber(
            locale: resolvedLocale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange]
        )

        let assetStatus = await AssetInventory.status(forModules: [transcriber])
        switch assetStatus {
        case .installed:
            break
        case .supported, .downloading:
            onUpdate(.status("Downloading on-device speech model (\(resolvedLocale.identifier))..."))
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        case .unsupported:
            throw LocalTranscriberError.unsupportedLocale(resolvedLocale.identifier)
        @unknown default:
            break
        }

        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw LocalTranscriberError.noCompatibleAudioFormat
        }

        let pcmConverter = PCMBufferConverter(targetFormat: targetFormat)
        let (inputStream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        try await analyzer.prepareToAnalyze(in: targetFormat)
        try await analyzer.start(inputSequence: inputStream)

        let speaker = self.speaker
        let logger = self.logger
        let resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    let text = Self.spokenText(String(result.text.characters))
                    if result.isFinal {
                        guard !text.isEmpty else {
                            onUpdate(.volatile(speaker: speaker, text: ""))
                            continue
                        }
                        let rawStart = result.range.start.seconds
                        let rawEnd = result.range.end.seconds
                        let fallbackOffset = max(offsetBase, offsetBase + Date().timeIntervalSince(sessionStartDate))
                        let startOffset = rawStart.isFinite && rawStart >= 0 ? (offsetBase + rawStart) : fallbackOffset
                        let endOffset = rawEnd.isFinite && (offsetBase + rawEnd) >= startOffset ? (offsetBase + rawEnd) : startOffset
                        let segment = TranscriptSegment(
                            speaker: speaker,
                            text: text,
                            startOffset: startOffset,
                            endOffset: endOffset,
                            timestamp: Date()
                        )
                        onUpdate(.finalized(segment))
                        onUpdate(.volatile(speaker: speaker, text: ""))
                    } else {
                        onUpdate(.volatile(speaker: speaker, text: text))
                    }
                }
            } catch is CancellationError {
                // Expected during shutdown
            } catch {
                logger.error("Transcription stream error (\(speaker.rawValue, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                onUpdate(.status("\(speaker.displayName) transcriber stopped: \(error.localizedDescription)"))
            }
        }

        lock.withLock {
            self.sessionStartDate = sessionStartDate
            self.transcriber = transcriber
            self.analyzer = analyzer
            self.converter = pcmConverter
            self.inputContinuation = continuation
            self.resultsTask = resultsTask
            self.isStopped = false
        }
    }

    /// Feeds a raw hardware PCM buffer into the on-device speech analyzer.
    public func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        let (activeConverter, continuation): (PCMBufferConverter?, AsyncStream<AnalyzerInput>.Continuation?) = lock.withLock {
            guard !isStopped else { return (nil, nil) }
            return (converter, inputContinuation)
        }

        guard let activeConverter, let continuation else { return }
        do {
            let converted = try activeConverter.convert(buffer)
            if converted.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
        } catch {
            logger.debug("Skipping buffer conversion error: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func stop() async {
        let (continuation, analyzer, resultsTask): (
            AsyncStream<AnalyzerInput>.Continuation?,
            SpeechAnalyzer?,
            Task<Void, Never>?
        ) = lock.withLock {
            guard !isStopped else { return (nil, nil, nil) }
            isStopped = true
            let state = (inputContinuation, self.analyzer, self.resultsTask)
            inputContinuation = nil
            self.analyzer = nil
            self.transcriber = nil
            self.converter = nil
            self.resultsTask = nil
            return state
        }

        continuation?.finish()
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        if let resultsTask {
            // Give the final segment a brief moment to flush, then clean up.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await resultsTask.value }
                group.addTask {
                    try? await Task.sleep(for: .seconds(2))
                    resultsTask.cancel()
                }
                await group.next()
                group.cancelAll()
            }
        }
    }
}
