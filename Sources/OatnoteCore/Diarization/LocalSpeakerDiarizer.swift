import AVFoundation
import Foundation
import OSLog

public struct DiarizedSpan: Sendable, Equatable {
    public let speakerID: String
    public let displayName: String
    public let startOffset: TimeInterval
    public let endOffset: TimeInterval

    public init(speakerID: String, displayName: String, startOffset: TimeInterval, endOffset: TimeInterval) {
        self.speakerID = speakerID
        self.displayName = displayName
        self.startOffset = startOffset
        self.endOffset = endOffset
    }
}

/// Pure overlap matching helper that assigns a transcript segment's time range to the best
/// diarized speaker span.
public enum SpeakerAlignment {
    public static func match(
        startOffset: TimeInterval,
        endOffset: TimeInterval,
        spans: [DiarizedSpan],
        maxGapSeconds: TimeInterval = 2.0
    ) -> DiarizedSpan? {
        guard !spans.isEmpty else { return nil }
        let segEnd = max(endOffset, startOffset + 0.5)

        var bestOverlap: TimeInterval = 0
        var bestOverlapSpan: DiarizedSpan?
        for span in spans {
            let overlapStart = max(startOffset, span.startOffset)
            let overlapEnd = min(segEnd, span.endOffset)
            let overlap = overlapEnd - overlapStart
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestOverlapSpan = span
            }
        }
        if let bestOverlapSpan {
            return bestOverlapSpan
        }

        let mid = (startOffset + segEnd) / 2.0
        var nearestSpan: DiarizedSpan?
        var nearestDistance = maxGapSeconds
        for span in spans {
            let distance: TimeInterval
            if mid < span.startOffset {
                distance = span.startOffset - mid
            } else if mid > span.endOffset {
                distance = mid - span.endOffset
            } else {
                distance = 0
            }
            if distance < nearestDistance {
                nearestDistance = distance
                nearestSpan = span
            }
        }
        return nearestSpan
    }
}

/// Runs local neural speaker diarization (`Reverb Diarization v1` + `WeSpeaker ResNet152-LM`
/// via `sherpa-onnx`) across both microphone (`.you`) and system audio (`.others`) tracks,
/// sharing one loaded neural model and one unified voiceprint/speaker cluster database.
public actor LocalSpeakerDiarizer {
    private struct ActiveSpeakerCluster {
        let id: String
        var name: String
        var embedding: [Float]
        let isPermanent: Bool
        var sampleCount: Int
    }

    private struct TrackState {
        var pendingSamples: [Float] = []
        var chunkStartOffset: TimeInterval = 0
        var spans: [DiarizedSpan] = []
    }

    public static var activeEngineName: String {
        if SherpaNeuralDiarizer.isInstalled {
            return "WeSpeaker ResNet152 + Reverb v1 (local neural)"
        }
        return "Built-in acoustic fallback"
    }

    private let logger = Logger(subsystem: "com.oatnote.app", category: "LocalSpeakerDiarizer")
    private let sampleRate: Double = 16_000
    private let chunkDurationSeconds: TimeInterval = 5.0
    private let neuralMatchThreshold: Float = 0.44
    private let acousticMatchThreshold: Float = 0.16

    private let voiceprintStore: VoiceprintStore
    private let micConverter: PCMBufferConverter
    private let systemConverter: PCMBufferConverter
    private let fallbackExtractor = AcousticVoiceprintExtractor()
    private var neuralDiarizer: SherpaNeuralDiarizer?
    private var isPrepared = false

    private var clusters: [ActiveSpeakerCluster] = []
    private var nextSpeakerNumber = 1
    private var tracks: [TranscriptTrack: TrackState] = [
        .you: TrackState(),
        .others: TrackState()
    ]
    private var onSpansUpdated: (@Sendable (TranscriptTrack, [DiarizedSpan]) -> Void)?

    public init(voiceprintStore: VoiceprintStore) {
        self.voiceprintStore = voiceprintStore
        let format16kMono = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        self.micConverter = PCMBufferConverter(targetFormat: format16kMono)
        self.systemConverter = PCMBufferConverter(targetFormat: format16kMono)
    }

    public func prepare(
        startingOffset: TimeInterval,
        onStatus: @escaping @Sendable (String?) -> Void,
        onSpansUpdated: @escaping @Sendable (TranscriptTrack, [DiarizedSpan]) -> Void
    ) async {
        for track in TranscriptTrack.allCases {
            var state = tracks[track] ?? TrackState()
            state.pendingSamples = []
            state.chunkStartOffset = startingOffset
            tracks[track] = state
        }
        self.onSpansUpdated = onSpansUpdated

        if neuralDiarizer == nil && SherpaNeuralDiarizer.isInstalled {
            onStatus("Loading local neural speaker model...")
            self.neuralDiarizer = SherpaNeuralDiarizer()
            onStatus(nil)
        }

        if clusters.isEmpty {
            let expectedDim = neuralDiarizer?.embeddingDimension ?? AcousticVoiceprintExtractor.embeddingDimension
            let saved = voiceprintStore.loadAll(matchingDimension: expectedDim)
            clusters = saved.map { vp in
                ActiveSpeakerCluster(
                    id: vp.id,
                    name: vp.name,
                    embedding: vp.embedding,
                    isPermanent: true,
                    sampleCount: 3
                )
            }
            logger.info("Speaker diarizer ready (\(Self.activeEngineName, privacy: .public)) with \(saved.count, privacy: .public) saved voiceprints")
        }

        isPrepared = true
        // Drain any audio samples that arrived while the neural model was finishing startup.
        for track in TranscriptTrack.allCases {
            drainReadyChunks(for: track)
        }
    }

    public nonisolated func enqueueAudioBuffer(_ buffer: AVAudioPCMBuffer, track: TranscriptTrack) {
        let converter = (track == .you) ? micConverter : systemConverter
        guard let converted = try? converter.convert(buffer),
              let channelData = converted.floatChannelData else { return }
        let count = Int(converted.frameLength)
        guard count > 0 else { return }

        let ptr = channelData[0]
        let samples = Array(UnsafeBufferPointer(start: ptr, count: count))
        Task {
            await self.appendSamples(samples, track: track)
        }
    }

    public func appendSamples(_ samples: [Float], track: TranscriptTrack) {
        guard !samples.isEmpty else { return }
        var state = tracks[track] ?? TrackState()
        state.pendingSamples.append(contentsOf: samples)
        tracks[track] = state

        guard isPrepared else { return }
        drainReadyChunks(for: track)
    }

    private func drainReadyChunks(for track: TranscriptTrack) {
        let targetSamples = Int(sampleRate * chunkDurationSeconds)
        var state = tracks[track] ?? TrackState()
        while state.pendingSamples.count >= targetSamples {
            let chunk = Array(state.pendingSamples.prefix(targetSamples))
            state.pendingSamples.removeFirst(targetSamples)
            let offset = state.chunkStartOffset
            state.chunkStartOffset += chunkDurationSeconds
            tracks[track] = state
            processChunk(chunk, track: track, atOffset: offset, duration: chunkDurationSeconds)
            state = tracks[track] ?? state
        }
        tracks[track] = state
    }

    public func flush(nextOffset: TimeInterval) {
        guard isPrepared else {
            for track in TranscriptTrack.allCases {
                var state = tracks[track] ?? TrackState()
                state.pendingSamples = []
                state.chunkStartOffset = max(state.chunkStartOffset, nextOffset)
                tracks[track] = state
            }
            return
        }
        let minFlushSamples = Int(sampleRate * 0.9)
        for track in TranscriptTrack.allCases {
            var state = tracks[track] ?? TrackState()
            if state.pendingSamples.count >= minFlushSamples {
                let chunk = state.pendingSamples
                let duration = Double(chunk.count) / sampleRate
                let offset = state.chunkStartOffset
                state.pendingSamples = []
                state.chunkStartOffset = max(offset + duration, nextOffset)
                tracks[track] = state
                processChunk(chunk, track: track, atOffset: offset, duration: duration)
            } else {
                state.pendingSamples = []
                state.chunkStartOffset = max(state.chunkStartOffset, nextOffset)
                tracks[track] = state
            }
        }
    }

    public func currentSpans(for track: TranscriptTrack) -> [DiarizedSpan] {
        tracks[track]?.spans ?? []
    }

    public func embedding(forSpeakerID speakerID: String) -> [Float]? {
        clusters.first(where: { $0.id == speakerID || $0.name == speakerID })?.embedding
    }

    public func allEmbeddings() -> [String: [Float]] {
        var result: [String: [Float]] = [:]
        for cluster in clusters {
            result[cluster.id] = cluster.embedding
            result[cluster.name] = cluster.embedding
        }
        return result
    }

    public func applyRename(speakerID: String, newName: String) {
        for idx in clusters.indices where clusters[idx].id == speakerID || clusters[idx].name == speakerID {
            clusters[idx].name = newName
        }
        for track in TranscriptTrack.allCases {
            guard var state = tracks[track] else { continue }
            state.spans = state.spans.map { span in
                guard span.speakerID == speakerID || span.displayName == speakerID else { return span }
                return DiarizedSpan(
                    speakerID: span.speakerID,
                    displayName: newName,
                    startOffset: span.startOffset,
                    endOffset: span.endOffset
                )
            }
            tracks[track] = state
        }
    }

    private func processChunk(_ samples: [Float], track: TranscriptTrack, atOffset offset: TimeInterval, duration: TimeInterval) {
        var peak: Float = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
        }
        guard peak > 0.008 else { return }

        var newSpans: [DiarizedSpan] = []

        if let neuralDiarizer {
            let segments = neuralDiarizer.diarizeChunk(samples, sampleRate: Int32(sampleRate))
            for seg in segments {
                let (id, name) = assignCluster(embedding: seg.embedding, threshold: neuralMatchThreshold)
                newSpans.append(
                    DiarizedSpan(
                        speakerID: id,
                        displayName: name,
                        startOffset: offset + seg.startSeconds,
                        endOffset: offset + seg.endSeconds
                    )
                )
            }
        } else if let embedding = fallbackExtractor.extractEmbedding(from: samples) {
            let (id, name) = assignCluster(embedding: embedding, threshold: acousticMatchThreshold)
            newSpans.append(
                DiarizedSpan(
                    speakerID: id,
                    displayName: name,
                    startOffset: offset,
                    endOffset: offset + duration
                )
            )
        }

        guard !newSpans.isEmpty else { return }
        var state = tracks[track] ?? TrackState()
        state.spans.append(contentsOf: newSpans)
        tracks[track] = state
        onSpansUpdated?(track, state.spans)
    }

    private func assignCluster(embedding: [Float], threshold: Float) -> (id: String, name: String) {
        var bestIndex: Int?
        var bestDistance = threshold

        for idx in clusters.indices where clusters[idx].embedding.count == embedding.count {
            let dist = VoiceprintStore.cosineDistance(clusters[idx].embedding, embedding)
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = idx
            }
        }

        if let idx = bestIndex {
            if !clusters[idx].isPermanent {
                var blended = [Float](repeating: 0, count: embedding.count)
                for i in 0..<embedding.count {
                    blended[i] = 0.8 * clusters[idx].embedding[i] + 0.2 * embedding[i]
                }
                clusters[idx].embedding = VoiceprintStore.l2Normalize(blended)
                clusters[idx].sampleCount += 1
            }
            return (clusters[idx].id, clusters[idx].name)
        } else {
            let num = nextSpeakerNumber
            nextSpeakerNumber += 1
            let id = "speaker-\(num)"
            let name = "Speaker \(num)"
            clusters.append(
                ActiveSpeakerCluster(
                    id: id,
                    name: name,
                    embedding: embedding,
                    isPermanent: false,
                    sampleCount: 1
                )
            )
            return (id, name)
        }
    }
}
