import Foundation
import OSLog
import SherpaOnnxC

public struct NeuralDiarizationSegment: Sendable {
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval
    public let embedding: [Float]
}

/// Native Swift wrapper over `sherpa-onnx` running Rev.ai's Reverb Diarization v1
/// segmentation model paired with WeSpeaker ResNet152-LM (256D neural speaker embeddings).
/// Both ONNX models live locally in `~/Library/Application Support/Oatnote/Models`.
public final class SherpaNeuralDiarizer: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "SherpaNeuralDiarizer")

    public static var appSupportModelsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Oatnote/Models", isDirectory: true)
    }

    public static var bundledModelsDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Models", isDirectory: true)
    }

    /// Prefers ONNX models bundled inside `Oatnote.app/Contents/Resources/Models/` so distributed
    /// app builds work immediately with zero setup, falling back to Application Support for dev/tests.
    public static var modelsDirectory: URL {
        if let bundled = bundledModelsDirectory,
           hasRequiredModels(in: bundled) {
            return bundled
        }
        return appSupportModelsDirectory
    }

    public static var segmentationModelURL: URL {
        modelsDirectory
            .appendingPathComponent("sherpa-onnx-reverb-diarization-v1", isDirectory: true)
            .appendingPathComponent("model.onnx")
    }

    public static var embeddingModelURL: URL {
        modelsDirectory.appendingPathComponent("wespeaker_en_voxceleb_resnet152_LM.onnx")
    }

    public static var isInstalled: Bool {
        hasRequiredModels(in: modelsDirectory)
    }

    private static func hasRequiredModels(in directory: URL) -> Bool {
        let seg = directory
            .appendingPathComponent("sherpa-onnx-reverb-diarization-v1", isDirectory: true)
            .appendingPathComponent("model.onnx")
        let emb = directory.appendingPathComponent("wespeaker_en_voxceleb_resnet152_LM.onnx")
        return FileManager.default.fileExists(atPath: seg.path)
            && FileManager.default.fileExists(atPath: emb.path)
    }

    private let diarizerPtr: OpaquePointer
    private let extractorPtr: OpaquePointer
    public let embeddingDimension: Int

    public init?(
        segmentationModelPath: String = SherpaNeuralDiarizer.segmentationModelURL.path,
        embeddingModelPath: String = SherpaNeuralDiarizer.embeddingModelURL.path,
        numThreads: Int32 = 4
    ) {
        guard FileManager.default.fileExists(atPath: segmentationModelPath),
              FileManager.default.fileExists(atPath: embeddingModelPath) else {
            return nil
        }

        var createdDiarizer: OpaquePointer?
        var createdExtractor: OpaquePointer?

        segmentationModelPath.withCString { segCStr in
            embeddingModelPath.withCString { embCStr in
                "cpu".withCString { providerCStr in
                    var sdConfig = SherpaOnnxOfflineSpeakerDiarizationConfig()
                    sdConfig.segmentation.pyannote.model = segCStr
                    sdConfig.segmentation.num_threads = numThreads
                    sdConfig.segmentation.debug = 0
                    sdConfig.segmentation.provider = providerCStr

                    sdConfig.embedding.model = embCStr
                    sdConfig.embedding.num_threads = numThreads
                    sdConfig.embedding.debug = 0
                    sdConfig.embedding.provider = providerCStr

                    sdConfig.clustering.num_clusters = -1
                    sdConfig.clustering.threshold = 0.5
                    sdConfig.clustering.compute_confidence = 0

                    sdConfig.min_duration_on = 0.35
                    sdConfig.min_duration_off = 0.4

                    createdDiarizer = SherpaOnnxCreateOfflineSpeakerDiarization(&sdConfig)

                    var embConfig = SherpaOnnxSpeakerEmbeddingExtractorConfig()
                    embConfig.model = embCStr
                    embConfig.num_threads = numThreads
                    embConfig.debug = 0
                    embConfig.provider = providerCStr

                    createdExtractor = SherpaOnnxCreateSpeakerEmbeddingExtractor(&embConfig)
                }
            }
        }

        guard let diarizer = createdDiarizer, let extractor = createdExtractor else {
            if let d = createdDiarizer { SherpaOnnxDestroyOfflineSpeakerDiarization(d) }
            if let e = createdExtractor { SherpaOnnxDestroySpeakerEmbeddingExtractor(e) }
            return nil
        }

        self.diarizerPtr = diarizer
        self.extractorPtr = extractor
        self.embeddingDimension = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(extractor))
        logger.info("Loaded Reverb v1 + WeSpeaker ResNet152-LM (dim=\(self.embeddingDimension, privacy: .public))")
    }

    deinit {
        SherpaOnnxDestroyOfflineSpeakerDiarization(diarizerPtr)
        SherpaOnnxDestroySpeakerEmbeddingExtractor(extractorPtr)
    }

    /// Runs neural segmentation on a 16 kHz mono audio chunk and extracts a 256D WeSpeaker
    /// neural voiceprint for each detected speech segment.
    public func diarizeChunk(_ samples: [Float], sampleRate: Int32 = 16_000) -> [NeuralDiarizationSegment] {
        guard samples.count >= Int(sampleRate) / 2 else { return [] }

        let resultOpt = samples.withUnsafeBufferPointer { buf -> OpaquePointer? in
            guard let base = buf.baseAddress else { return nil }
            return SherpaOnnxOfflineSpeakerDiarizationProcess(diarizerPtr, base, Int32(buf.count))
        }
        guard let result = resultOpt else { return [] }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result) }

        let count = Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
        guard count > 0, let segPtr = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else {
            return []
        }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroySegment(segPtr) }

        var output: [NeuralDiarizationSegment] = []
        output.reserveCapacity(count)

        for i in 0..<count {
            let seg = segPtr[i]
            let startIdx = max(0, Int(Double(seg.start) * Double(sampleRate)))
            let endIdx = min(samples.count, Int(Double(seg.end) * Double(sampleRate)))
            guard endIdx - startIdx >= Int(Double(sampleRate) * 0.35) else { continue }

            let slice = Array(samples[startIdx..<endIdx])
            if let embedding = extractEmbedding(from: slice, sampleRate: sampleRate) {
                output.append(
                    NeuralDiarizationSegment(
                        startSeconds: TimeInterval(seg.start),
                        endSeconds: TimeInterval(seg.end),
                        embedding: embedding
                    )
                )
            }
        }
        return output
    }

    /// Extracts an L2-normalized neural voice embedding from 16 kHz mono audio samples.
    public func extractEmbedding(from samples: [Float], sampleRate: Int32 = 16_000) -> [Float]? {
        guard !samples.isEmpty, let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractorPtr) else {
            return nil
        }
        defer { SherpaOnnxDestroyOnlineStream(stream) }

        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            SherpaOnnxOnlineStreamAcceptWaveform(stream, sampleRate, base, Int32(buf.count))
        }
        SherpaOnnxOnlineStreamInputFinished(stream)

        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractorPtr, stream) != 0,
              let rawPtr = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractorPtr, stream) else {
            return nil
        }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(rawPtr) }

        let raw = Array(UnsafeBufferPointer(start: rawPtr, count: embeddingDimension))
        return VoiceprintStore.l2Normalize(raw)
    }
}
