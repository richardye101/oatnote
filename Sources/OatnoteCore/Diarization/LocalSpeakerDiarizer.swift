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
        maxGapSeconds: TimeInterval = 2.5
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

/// Pure clustering helper for online speaker assignment and post-session cluster consolidation.
/// Enforces a minimum speech duration before spawning a new speaker cluster so short filler
/// utterances ("yeah", "okay") attach to existing speakers instead of creating phantom clusters.
public enum DiarizationSensitivity: String, CaseIterable, Codable, Sendable {
    case strict = "Strict"
    case balanced = "Balanced"
    case relaxed = "Relaxed"

    public var matchThreshold: Float {
        switch self {
        case .strict: return 0.42
        case .balanced: return 0.48
        case .relaxed: return 0.55
        }
    }

    public var shortClipMatchThreshold: Float {
        switch self {
        case .strict: return 0.62
        case .balanced: return 0.68
        case .relaxed: return 0.74
        }
    }

    public var mergeThreshold: Float {
        switch self {
        case .strict: return 0.35
        case .balanced: return 0.40
        case .relaxed: return 0.46
        }
    }
}

public struct SpeakerClusterEngine: Sendable {
    public struct Cluster: Sendable, Equatable {
        public let id: String
        public var name: String
        public var embedding: [Float]
        public let isPermanent: Bool
        public var sampleCount: Int
        /// A saved voice's samples. Matching uses the closest one.
        public var samples: [[Float]]
        /// The average of what this speaker actually sounded like in this meeting. For a saved voice
        /// this differs from `embedding`, and it is what gets remembered when the speaker is renamed.
        public var observed: [Float]?
        public var observedCount: Int

        public init(
            id: String,
            name: String,
            embedding: [Float],
            isPermanent: Bool,
            sampleCount: Int = 1,
            samples: [[Float]]? = nil
        ) {
            self.id = id
            self.name = name
            self.embedding = embedding
            self.isPermanent = isPermanent
            self.sampleCount = sampleCount
            self.samples = samples ?? [embedding]
            self.observed = isPermanent ? nil : embedding
            self.observedCount = isPermanent ? 0 : 1
        }

        func distance(to vector: [Float]) -> Float {
            guard isPermanent, !samples.isEmpty else {
                return VoiceprintStore.cosineDistance(embedding, vector)
            }
            return samples.map { VoiceprintStore.cosineDistance($0, vector) }.min() ?? 2.0
        }

        mutating func observe(_ vector: [Float]) {
            guard let observed, observed.count == vector.count else {
                self.observed = vector
                observedCount = 1
                return
            }
            let weight = Float(observedCount)
            var blended = [Float](repeating: 0, count: vector.count)
            for i in 0..<vector.count {
                blended[i] = observed[i] * weight + vector[i]
            }
            self.observed = VoiceprintStore.l2Normalize(blended)
            observedCount += 1
        }
    }

    public var clusters: [Cluster] = []
    public var nextSpeakerNumber = 1
    public var matchThreshold: Float
    public var shortClipMatchThreshold: Float
    public var mergeThreshold: Float
    public var minNewSpeakerDuration: TimeInterval
    public var maxSessionSpeakers: Int

    public init(
        matchThreshold: Float = DiarizationSensitivity.balanced.matchThreshold,
        shortClipMatchThreshold: Float = DiarizationSensitivity.balanced.shortClipMatchThreshold,
        mergeThreshold: Float = DiarizationSensitivity.balanced.mergeThreshold,
        minNewSpeakerDuration: TimeInterval = 1.6,
        maxSessionSpeakers: Int = 12
    ) {
        self.matchThreshold = matchThreshold
        self.shortClipMatchThreshold = shortClipMatchThreshold
        self.mergeThreshold = mergeThreshold
        self.minNewSpeakerDuration = minNewSpeakerDuration
        self.maxSessionSpeakers = maxSessionSpeakers
    }

    public mutating func assign(
        embedding: [Float],
        duration: TimeInterval,
        preferYouBonus: Float = 0,
        fallbackSpeaker: (id: String, name: String)? = nil
    ) -> (id: String, name: String)? {
        var bestIndex: Int?
        var bestDistance: Float = .greatestFiniteMagnitude

        for idx in clusters.indices where clusters[idx].embedding.count == embedding.count {
            var dist = clusters[idx].distance(to: embedding)
            if preferYouBonus > 0 && clusters[idx].name == "You" {
                dist = max(0, dist - preferYouBonus)
            }
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = idx
            }
        }

        // 1. Confident match against an existing speaker cluster
        if let idx = bestIndex, bestDistance < matchThreshold {
            if duration >= 1.2 {
                clusters[idx].observe(embedding)
            }
            // Only update the running centroid with reasonably long, clean segments (>= 1.2s)
            if !clusters[idx].isPermanent && duration >= 1.2 {
                var blended = [Float](repeating: 0, count: embedding.count)
                for i in 0..<embedding.count {
                    blended[i] = 0.82 * clusters[idx].embedding[i] + 0.18 * embedding[i]
                }
                clusters[idx].embedding = VoiceprintStore.l2Normalize(blended)
                clusters[idx].sampleCount += 1
            }
            return (clusters[idx].id, clusters[idx].name)
        }

        // 2. Short clip (< minNewSpeakerDuration): NEVER spawn a phantom speaker cluster.
        // Attach to the closest existing speaker if reasonably close, otherwise reuse recent track speaker.
        let sessionSpeakerCount = clusters.filter { !$0.isPermanent }.count
        if duration < minNewSpeakerDuration || sessionSpeakerCount >= maxSessionSpeakers {
            if let idx = bestIndex, bestDistance < shortClipMatchThreshold {
                return (clusters[idx].id, clusters[idx].name)
            }
            if let fallback = fallbackSpeaker {
                return fallback
            }
            if let idx = bestIndex {
                return (clusters[idx].id, clusters[idx].name)
            }
            return nil
        }

        // 3. Long, distinct voice (>= 1.6s, distance >= matchThreshold): create a new speaker cluster
        let num = nextSpeakerNumber
        nextSpeakerNumber += 1
        let id = "speaker-\(num)"
        let name = "Speaker \(num)"
        clusters.append(
            Cluster(
                id: id,
                name: name,
                embedding: embedding,
                isPermanent: false,
                sampleCount: 1
            )
        )
        return (id, name)
    }

    /// Consolidates any non-permanent session clusters whose centroids drifted within `mergeThreshold`.
    /// Returns a map of `absorbedSpeakerID -> (targetID, targetName)` so existing spans can be relabeled.
    public mutating func consolidateSimilarClusters() -> [String: (id: String, name: String)] {
        var remapped: [String: (id: String, name: String)] = [:]
        var mergedAny = true

        while mergedAny {
            mergedAny = false
            var bestPair: (keep: Int, drop: Int, dist: Float)?

            for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count {
                    guard clusters[i].embedding.count == clusters[j].embedding.count else { continue }
                    // Never absorb a permanent saved voiceprint into another permanent voiceprint
                    if clusters[i].isPermanent && clusters[j].isPermanent { continue }
                    let dist = VoiceprintStore.cosineDistance(clusters[i].embedding, clusters[j].embedding)
                    if dist < mergeThreshold {
                        let keepIdx: Int
                        let dropIdx: Int
                        if clusters[i].isPermanent {
                            keepIdx = i; dropIdx = j
                        } else if clusters[j].isPermanent {
                            keepIdx = j; dropIdx = i
                        } else if clusters[i].sampleCount >= clusters[j].sampleCount {
                            keepIdx = i; dropIdx = j
                        } else {
                            keepIdx = j; dropIdx = i
                        }
                        if bestPair == nil || dist < bestPair!.dist {
                            bestPair = (keepIdx, dropIdx, dist)
                        }
                    }
                }
            }

            if let pair = bestPair {
                let kept = clusters[pair.keep]
                let dropped = clusters[pair.drop]

                if !kept.isPermanent {
                    let w1 = Float(max(1, kept.sampleCount))
                    let w2 = Float(max(1, dropped.sampleCount))
                    let total = w1 + w2
                    var combined = [Float](repeating: 0, count: kept.embedding.count)
                    for k in 0..<kept.embedding.count {
                        combined[k] = (kept.embedding[k] * w1 + dropped.embedding[k] * w2) / total
                    }
                    clusters[pair.keep].embedding = VoiceprintStore.l2Normalize(combined)
                    clusters[pair.keep].sampleCount = kept.sampleCount + dropped.sampleCount
                }
                if let droppedObserved = dropped.observed {
                    if let keptObserved = kept.observed, keptObserved.count == droppedObserved.count {
                        let w1 = Float(max(1, kept.observedCount))
                        let w2 = Float(max(1, dropped.observedCount))
                        var combined = [Float](repeating: 0, count: keptObserved.count)
                        for k in 0..<keptObserved.count {
                            combined[k] = keptObserved[k] * w1 + droppedObserved[k] * w2
                        }
                        clusters[pair.keep].observed = VoiceprintStore.l2Normalize(combined)
                    } else {
                        clusters[pair.keep].observed = droppedObserved
                    }
                    clusters[pair.keep].observedCount = kept.observedCount + dropped.observedCount
                }

                remapped[dropped.id] = (kept.id, kept.name)
                for (oldKey, target) in remapped where target.id == dropped.id {
                    remapped[oldKey] = (kept.id, kept.name)
                }

                clusters.remove(at: pair.drop)
                mergedAny = true
            }
        }

        return remapped
    }
}

/// Runs local neural speaker diarization (`Reverb Diarization v1` + `WeSpeaker ResNet152-LM`
/// via `sherpa-onnx`) across both microphone (`.you`) and system audio (`.others`) tracks,
/// sharing one loaded neural model and one unified voiceprint/speaker cluster database.
public actor LocalSpeakerDiarizer {
    private struct TrackState {
        var pendingSamples: [Float] = []
        var chunkStartOffset: TimeInterval = 0
        var spans: [DiarizedSpan] = []
        var lastAssignedSpeaker: (id: String, name: String)?
    }

    public static var activeEngineName: String {
        if SherpaNeuralDiarizer.isInstalled {
            return "WeSpeaker ResNet152 + Reverb v1 (local neural)"
        }
        return "Built-in acoustic fallback"
    }

    private let logger = Logger(subsystem: "com.oatnote.app", category: "LocalSpeakerDiarizer")
    private let sampleRate: Double = 16_000
    private let chunkDurationSeconds: TimeInterval = 8.0

    private let voiceprintStore: VoiceprintStore
    private let micConverter: PCMBufferConverter
    private let systemConverter: PCMBufferConverter
    private let fallbackExtractor = AcousticVoiceprintExtractor()
    private var neuralDiarizer: SherpaNeuralDiarizer?
    private var isPrepared = false

    private var clusterEngine = SpeakerClusterEngine()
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
        sensitivity: DiarizationSensitivity = .balanced,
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

        if neuralDiarizer != nil {
            clusterEngine.matchThreshold = sensitivity.matchThreshold
            clusterEngine.shortClipMatchThreshold = sensitivity.shortClipMatchThreshold
            clusterEngine.mergeThreshold = sensitivity.mergeThreshold
        } else {
            clusterEngine.matchThreshold = 0.16
            clusterEngine.shortClipMatchThreshold = 0.25
            clusterEngine.mergeThreshold = 0.13
        }

        if clusterEngine.clusters.isEmpty {
            let expectedDim = neuralDiarizer?.embeddingDimension ?? AcousticVoiceprintExtractor.embeddingDimension
            let saved = voiceprintStore.loadAll(matchingDimension: expectedDim)
            clusterEngine.clusters = saved.map { vp in
                SpeakerClusterEngine.Cluster(
                    id: vp.id,
                    name: vp.name,
                    embedding: vp.embedding,
                    isPermanent: true,
                    sampleCount: 5,
                    samples: vp.samples
                )
            }
            logger.info("Speaker diarizer ready (\(Self.activeEngineName, privacy: .public)) with \(saved.count, privacy: .public) saved voiceprints")
        }

        isPrepared = true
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
        let minFlushSamples = Int(sampleRate * 1.0)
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

        // Consolidate any session speaker clusters that drifted close together
        let remapped = clusterEngine.consolidateSimilarClusters()
        if !remapped.isEmpty {
            for track in TranscriptTrack.allCases {
                guard var state = tracks[track] else { continue }
                state.spans = state.spans.map { span in
                    if let target = remapped[span.speakerID] {
                        return DiarizedSpan(
                            speakerID: target.id,
                            displayName: target.name,
                            startOffset: span.startOffset,
                            endOffset: span.endOffset
                        )
                    }
                    return span
                }
                tracks[track] = state
                onSpansUpdated?(track, state.spans)
            }
        }
    }

    public func currentSpans(for track: TranscriptTrack) -> [DiarizedSpan] {
        tracks[track]?.spans ?? []
    }

    /// What this speaker actually sounded like in the meeting, or nil if they were never heard.
    /// A saved voice's stored samples are deliberately not returned: remembering those under a new
    /// name would copy one person's voice onto another.
    public func voice(forSpeakerID speakerID: String) -> MeetingVoice? {
        guard let cluster = clusterEngine.clusters.first(where: { $0.id == speakerID || $0.name == speakerID }),
              let observed = cluster.observed else { return nil }
        return MeetingVoice(
            embedding: observed,
            matchedVoiceprintID: cluster.isPermanent ? cluster.id : nil,
            sampleCount: cluster.observedCount
        )
    }

    /// Every speaker heard so far, keyed by speaker ID and by current name.
    public func allVoices() -> [String: MeetingVoice] {
        var result: [String: MeetingVoice] = [:]
        for cluster in clusterEngine.clusters {
            guard let observed = cluster.observed else { continue }
            let voice = MeetingVoice(
                embedding: observed,
                matchedVoiceprintID: cluster.isPermanent ? cluster.id : nil,
                sampleCount: cluster.observedCount
            )
            result[cluster.id] = voice
            if (result[cluster.name]?.sampleCount ?? 0) < voice.sampleCount {
                result[cluster.name] = voice
            }
        }
        return result
    }

    public func applyRename(speakerID: String, newName: String) {
        for idx in clusterEngine.clusters.indices
        where clusterEngine.clusters[idx].id == speakerID || clusterEngine.clusters[idx].name == speakerID {
            clusterEngine.clusters[idx].name = newName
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
            if let last = state.lastAssignedSpeaker, last.id == speakerID || last.name == speakerID {
                state.lastAssignedSpeaker = (last.id, newName)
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
        guard peak > 0.012 else { return }

        var state = tracks[track] ?? TrackState()
        var newSpans: [DiarizedSpan] = []
        // On the local microphone track, give a gentle preference to the user's saved "You" voiceprint
        // so minor mic distance changes don't split your own voice into phantom speakers.
        let youBonus: Float = (track == .you) ? 0.08 : 0.0

        if let neuralDiarizer {
            let segments = neuralDiarizer.diarizeChunk(samples, sampleRate: Int32(sampleRate))
            for seg in segments {
                let segDuration = max(0, seg.endSeconds - seg.startSeconds)
                if let assigned = clusterEngine.assign(
                    embedding: seg.embedding,
                    duration: segDuration,
                    preferYouBonus: youBonus,
                    fallbackSpeaker: state.lastAssignedSpeaker
                ) {
                    state.lastAssignedSpeaker = assigned
                    newSpans.append(
                        DiarizedSpan(
                            speakerID: assigned.id,
                            displayName: assigned.name,
                            startOffset: offset + seg.startSeconds,
                            endOffset: offset + seg.endSeconds
                        )
                    )
                }
            }
        } else if let embedding = fallbackExtractor.extractEmbedding(from: samples) {
            if let assigned = clusterEngine.assign(
                embedding: embedding,
                duration: duration,
                preferYouBonus: youBonus,
                fallbackSpeaker: state.lastAssignedSpeaker
            ) {
                state.lastAssignedSpeaker = assigned
                newSpans.append(
                    DiarizedSpan(
                        speakerID: assigned.id,
                        displayName: assigned.name,
                        startOffset: offset,
                        endOffset: offset + duration
                    )
                )
            }
        }

        guard !newSpans.isEmpty else { return }
        state.spans.append(contentsOf: newSpans)
        tracks[track] = state
        onSpansUpdated?(track, state.spans)
    }
}
