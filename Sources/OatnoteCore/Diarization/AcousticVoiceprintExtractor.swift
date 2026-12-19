import Accelerate
import Foundation

/// Pure-Swift + Apple Accelerate (`vDSP`) on-device voiceprint extractor.
/// Computes a 64-dimensional L2-normalized acoustic signature (20 MFCC means, 20 MFCC stds,
/// 16 delta-MFCC means, 4 pitch/F0 stats, 4 spectral shape stats) with zero external downloads.
public final class AcousticVoiceprintExtractor: @unchecked Sendable {
    public static let sampleRate: Float = 16_000
    public static let frameSize = 512
    public static let hopSize = 160
    public static let numMelBands = 26
    public static let numMFCC = 20
    public static let embeddingDimension = 64

    private let fftBins = frameSize / 2
    private let hannWindow: [Float]
    private let melFilterbank: [[Float]]
    private let dctMatrix: [[Float]]
    private let fftSetup: vDSP_DFT_Setup?

    public init() {
        // Precompute Hann window
        var window = [Float](repeating: 0, count: Self.frameSize)
        vDSP_hann_window(&window, vDSP_Length(Self.frameSize), Int32(vDSP_HANN_NORM))
        self.hannWindow = window

        // Precompute 26 triangular Mel filterbanks spanning 80 Hz ... 7600 Hz
        let lowMel = Self.hzToMel(80)
        let highMel = Self.hzToMel(7600)
        let melPoints = (0...(Self.numMelBands + 1)).map { i in
            lowMel + (highMel - lowMel) * Float(i) / Float(Self.numMelBands + 1)
        }
        let binPoints = melPoints.map { mel -> Int in
            let hz = Self.melToHz(mel)
            return min(max(Int(floor((Float(Self.frameSize) + 1) * hz / Self.sampleRate)), 0), Self.frameSize / 2 - 1)
        }

        var bank: [[Float]] = []
        bank.reserveCapacity(Self.numMelBands)
        for m in 1...Self.numMelBands {
            var filter = [Float](repeating: 0, count: Self.frameSize / 2)
            let left = binPoints[m - 1]
            let center = max(binPoints[m], left + 1)
            let right = max(binPoints[m + 1], center + 1)
            for k in left..<min(center, filter.count) {
                filter[k] = Float(k - left) / Float(center - left)
            }
            for k in center..<min(right, filter.count) {
                filter[k] = Float(right - k) / Float(right - center)
            }
            bank.append(filter)
        }
        self.melFilterbank = bank

        // Precompute DCT-II matrix for c1 ... c20 (skipping c0 loudness term for volume invariance)
        let scale = sqrt(2.0 / Float(Self.numMelBands))
        var dct: [[Float]] = []
        dct.reserveCapacity(Self.numMFCC)
        for k in 1...Self.numMFCC {
            var row = [Float](repeating: 0, count: Self.numMelBands)
            for n in 0..<Self.numMelBands {
                row[n] = scale * cos(Float.pi * Float(k) * (Float(n) + 0.5) / Float(Self.numMelBands))
            }
            dct.append(row)
        }
        self.dctMatrix = dct

        self.fftSetup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(Self.frameSize), .FORWARD)
    }

    deinit {
        if let fftSetup {
            vDSP_DFT_DestroySetup(fftSetup)
        }
    }

    /// Extracts a 64D L2-normalized voiceprint from 16 kHz mono Float32 samples.
    /// Returns nil if the clip does not contain enough voiced speech energy.
    public func extractEmbedding(from samples: [Float]) -> [Float]? {
        guard samples.count >= Self.frameSize * 3, let fftSetup else { return nil }

        // Pre-emphasis filter: y[n] = x[n] - 0.97 * x[n-1]
        var emphasized = [Float](repeating: 0, count: samples.count)
        emphasized[0] = samples[0]
        for i in 1..<samples.count {
            emphasized[i] = samples[i] - 0.97 * samples[i - 1]
        }

        var frameMFCCs: [[Float]] = []
        var f0Values: [Float] = []
        var centroids: [Float] = []
        var rolloffs: [Float] = []
        var zcrs: [Float] = []
        var totalFrames = 0

        var realIn = [Float](repeating: 0, count: fftBins)
        var imagIn = [Float](repeating: 0, count: fftBins)
        var realOut = [Float](repeating: 0, count: fftBins)
        var imagOut = [Float](repeating: 0, count: fftBins)
        var powerSpec = [Float](repeating: 0, count: fftBins)
        var windowed = [Float](repeating: 0, count: Self.frameSize)
        var logMel = [Float](repeating: 0, count: Self.numMelBands)

        var start = 0
        while start + Self.frameSize <= samples.count {
            totalFrames += 1
            defer { start += Self.hopSize }

            // Compute raw frame RMS for simple VAD
            var rms: Float = 0
            samples.withUnsafeBufferPointer { buf in
                vDSP_rmsqv(buf.baseAddress! + start, 1, &rms, vDSP_Length(Self.frameSize))
            }
            guard rms > 0.008 else { continue }

            // Apply Hann window to pre-emphasized frame
            emphasized.withUnsafeBufferPointer { buf in
                vDSP_vmul(buf.baseAddress! + start, 1, hannWindow, 1, &windowed, 1, vDSP_Length(Self.frameSize))
            }

            // Pack interleaved real input into split even/odd buffers for vDSP_DFT_zrop
            for i in 0..<fftBins {
                realIn[i] = windowed[2 * i]
                imagIn[i] = windowed[2 * i + 1]
            }

            vDSP_DFT_Execute(fftSetup, realIn, imagIn, &realOut, &imagOut)

            // Magnitude-squared power spectrum
            var totalPower: Float = 0
            var weightedFreq: Float = 0
            for k in 0..<fftBins {
                let p = realOut[k] * realOut[k] + imagOut[k] * imagOut[k]
                powerSpec[k] = p
                totalPower += p
                weightedFreq += p * Float(k)
            }
            guard totalPower > 1e-9 else { continue }

            // Spectral centroid & 85% rolloff (normalized to 0...1)
            centroids.append((weightedFreq / totalPower) / Float(fftBins))
            let targetPower = totalPower * 0.85
            var cumulative: Float = 0
            var rolloffBin = fftBins - 1
            for k in 0..<fftBins {
                cumulative += powerSpec[k]
                if cumulative >= targetPower {
                    rolloffBin = k
                    break
                }
            }
            rolloffs.append(Float(rolloffBin) / Float(fftBins))

            // Zero-crossing rate on raw frame
            var crossings = 0
            for i in 1..<Self.frameSize {
                let a = samples[start + i - 1]
                let b = samples[start + i]
                if (a >= 0 && b < 0) || (a < 0 && b >= 0) {
                    crossings += 1
                }
            }
            zcrs.append(Float(crossings) / Float(Self.frameSize))

            // Log Mel energies
            for m in 0..<Self.numMelBands {
                var energy: Float = 0
                vDSP_dotpr(powerSpec, 1, melFilterbank[m], 1, &energy, vDSP_Length(fftBins))
                logMel[m] = log(max(energy, 1e-8))
            }

            // 20 MFCCs via DCT-II
            var mfcc = [Float](repeating: 0, count: Self.numMFCC)
            for k in 0..<Self.numMFCC {
                var c: Float = 0
                vDSP_dotpr(logMel, 1, dctMatrix[k], 1, &c, vDSP_Length(Self.numMelBands))
                mfcc[k] = c
            }
            frameMFCCs.append(mfcc)

            // Estimate fundamental frequency (F0) via autocorrelation in 75 Hz ... 380 Hz
            if let f0 = estimateF0(samples: samples, offset: start, length: Self.frameSize) {
                f0Values.append(f0)
            }
        }

        guard frameMFCCs.count >= 10 else { return nil }

        // Compute MFCC mean (20 dims) & std (20 dims)
        let countF = Float(frameMFCCs.count)
        var meanMFCC = [Float](repeating: 0, count: Self.numMFCC)
        for frame in frameMFCCs {
            for k in 0..<Self.numMFCC {
                meanMFCC[k] += frame[k]
            }
        }
        for k in 0..<Self.numMFCC { meanMFCC[k] /= countF }

        var stdMFCC = [Float](repeating: 0, count: Self.numMFCC)
        for frame in frameMFCCs {
            for k in 0..<Self.numMFCC {
                let d = frame[k] - meanMFCC[k]
                stdMFCC[k] += d * d
            }
        }
        for k in 0..<Self.numMFCC { stdMFCC[k] = sqrt(stdMFCC[k] / countF) }

        // Delta-MFCC mean magnitude (16 dims)
        var deltaMean = [Float](repeating: 0, count: 16)
        if frameMFCCs.count > 2 {
            let deltaCount = Float(frameMFCCs.count - 2)
            for t in 1..<(frameMFCCs.count - 1) {
                for k in 0..<16 {
                    deltaMean[k] += abs(frameMFCCs[t + 1][k] - frameMFCCs[t - 1][k]) * 0.5
                }
            }
            for k in 0..<16 { deltaMean[k] /= deltaCount }
        }

        // Pitch / F0 features (4 dims, scaled to match MFCC magnitude range)
        let sortedF0 = f0Values.sorted()
        let medianF0: Float = sortedF0.isEmpty ? 0 : sortedF0[sortedF0.count / 2]
        let meanF0: Float = f0Values.isEmpty ? 0 : (f0Values.reduce(0, +) / Float(f0Values.count))
        let stdF0: Float = f0Values.isEmpty ? 0 : sqrt(
            f0Values.reduce(0) { $0 + ($1 - meanF0) * ($1 - meanF0) } / Float(f0Values.count)
        )
        let voicedRatio = Float(frameMFCCs.count) / Float(max(totalFrames, 1))

        // Weight F0 strongly because vocal pitch is one of the clearest cues separating speakers.
        let pitchFeatures: [Float] = [
            (medianF0 / 150.0) * 6.0,
            (meanF0 / 150.0) * 6.0,
            (stdF0 / 60.0) * 2.5,
            voicedRatio * 2.0
        ]

        // Spectral shape stats (4 dims)
        let meanCentroid = centroids.reduce(0, +) / Float(max(centroids.count, 1))
        let stdCentroid = sqrt(
            centroids.reduce(0) { $0 + ($1 - meanCentroid) * ($1 - meanCentroid) } / Float(max(centroids.count, 1))
        )
        let meanRolloff = rolloffs.reduce(0, +) / Float(max(rolloffs.count, 1))
        let meanZCR = zcrs.reduce(0, +) / Float(max(zcrs.count, 1))
        let spectralFeatures: [Float] = [
            meanCentroid * 5.0,
            stdCentroid * 4.0,
            meanRolloff * 5.0,
            meanZCR * 4.0
        ]

        // Concatenate: 20 + 20 + 16 + 4 + 4 = 64 dims
        var vector: [Float] = []
        vector.reserveCapacity(Self.embeddingDimension)
        vector.append(contentsOf: meanMFCC)
        vector.append(contentsOf: stdMFCC)
        vector.append(contentsOf: deltaMean)
        vector.append(contentsOf: pitchFeatures)
        vector.append(contentsOf: spectralFeatures)

        return VoiceprintStore.l2Normalize(vector)
    }

    private func estimateF0(samples: [Float], offset: Int, length: Int) -> Float? {
        // 75 Hz ... 380 Hz at 16 kHz => lags 42 ... 213
        let minLag = 42
        let maxLag = min(213, length / 2)
        guard maxLag > minLag else { return nil }

        var zeroEnergy: Float = 0
        for i in 0..<length {
            let s = samples[offset + i]
            zeroEnergy += s * s
        }
        guard zeroEnergy > 1e-6 else { return nil }

        var bestLag = 0
        var bestCorr: Float = 0.35
        for lag in minLag...maxLag {
            var corr: Float = 0
            let limit = length - lag
            for i in 0..<limit {
                corr += samples[offset + i] * samples[offset + i + lag]
            }
            let normalized = corr / zeroEnergy
            if normalized > bestCorr {
                bestCorr = normalized
                bestLag = lag
            }
        }
        guard bestLag > 0 else { return nil }
        return Self.sampleRate / Float(bestLag)
    }

    private static func hzToMel(_ hz: Float) -> Float {
        2595.0 * log10(1.0 + hz / 700.0)
    }

    private static func melToHz(_ mel: Float) -> Float {
        700.0 * (pow(10.0, mel / 2595.0) - 1.0)
    }
}
