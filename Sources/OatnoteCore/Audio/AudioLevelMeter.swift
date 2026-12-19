import AVFoundation
import Foundation

public enum AudioLevelMeter {
    /// Returns a normalized visual level in 0.0...1.0 derived from the buffer's RMS power in dB.
    public static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }

        var sumSquares: Float = 0
        var sampleCount = 0

        if let floatData = buffer.floatChannelData {
            let channels = Int(buffer.format.channelCount)
            if buffer.format.isInterleaved {
                let total = frameCount * channels
                let ptr = floatData[0]
                for i in 0..<total {
                    let s = ptr[i]
                    sumSquares += s * s
                }
                sampleCount = total
            } else {
                for ch in 0..<channels {
                    let ptr = floatData[ch]
                    for i in 0..<frameCount {
                        let s = ptr[i]
                        sumSquares += s * s
                    }
                }
                sampleCount = frameCount * channels
            }
        } else if let int16Data = buffer.int16ChannelData {
            let channels = Int(buffer.format.channelCount)
            let scale: Float = 1.0 / 32768.0
            for ch in 0..<channels {
                let ptr = int16Data[ch]
                for i in 0..<frameCount {
                    let s = Float(ptr[i]) * scale
                    sumSquares += s * s
                }
            }
            sampleCount = frameCount * channels
        } else {
            return 0
        }

        guard sampleCount > 0 else { return 0 }
        let rms = sqrt(sumSquares / Float(sampleCount))
        guard rms > 0.00001 else { return 0 }

        // Map -55 dB ... -6 dB to 0.0 ... 1.0 for responsive speech metering.
        let db = 20.0 * log10(rms)
        let normalized = (db + 55.0) / 49.0
        return min(max(normalized, 0), 1)
    }
}
