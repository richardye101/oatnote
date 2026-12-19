import AVFoundation
import Foundation

public enum AudioConversionError: LocalizedError {
    case couldNotCreateConverter(from: AVAudioFormat, to: AVAudioFormat)
    case couldNotAllocateOutputBuffer
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .couldNotCreateConverter(let from, let to):
            return "Could not convert audio from \(from) to \(to)."
        case .couldNotAllocateOutputBuffer:
            return "Could not allocate audio conversion buffer."
        case .conversionFailed(let message):
            return "Audio conversion failed: \(message)"
        }
    }
}

/// Converts arbitrary PCM buffers (hardware mic or Core Audio tap format) into the exact
/// `AVAudioFormat` expected by `SpeechAnalyzer`.
public final class PCMBufferConverter: @unchecked Sendable {
    public let targetFormat: AVAudioFormat
    private let lock = NSLock()
    private var lastSourceFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    public init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    public func convert(_ inputBuffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard inputBuffer.frameLength > 0 else {
            throw AudioConversionError.couldNotAllocateOutputBuffer
        }

        if inputBuffer.format == targetFormat {
            return inputBuffer
        }

        return try lock.withLock {
            let activeConverter: AVAudioConverter
            if let existing = converter, lastSourceFormat == inputBuffer.format {
                activeConverter = existing
            } else {
                guard let created = AVAudioConverter(from: inputBuffer.format, to: targetFormat) else {
                    throw AudioConversionError.couldNotCreateConverter(from: inputBuffer.format, to: targetFormat)
                }
                lastSourceFormat = inputBuffer.format
                converter = created
                activeConverter = created
            }

            let sampleRateRatio = targetFormat.sampleRate / inputBuffer.format.sampleRate
            let estimatedFrames = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * sampleRateRatio)) + 64
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(estimatedFrames, 1)) else {
                throw AudioConversionError.couldNotAllocateOutputBuffer
            }

            var didSupplyInput = false
            var conversionError: NSError?
            let status = activeConverter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if didSupplyInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didSupplyInput = true
                outStatus.pointee = .haveData
                return inputBuffer
            }

            if let conversionError {
                throw AudioConversionError.conversionFailed(conversionError.localizedDescription)
            }
            if status == .error {
                throw AudioConversionError.conversionFailed("AVAudioConverter returned error status.")
            }
            return outputBuffer
        }
    }
}
