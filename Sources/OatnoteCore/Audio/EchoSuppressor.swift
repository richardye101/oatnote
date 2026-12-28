import Accelerate
import AVFoundation
import Foundation

/// Removes call audio that the speakers play back into the mic, using the system audio Oatnote
/// already records as the reference.
///
/// Apple's voice processing does this better, but while it runs macOS turns every other app's mic
/// down by about 40 dB, so it cannot run during a Teams or Zoom call. This works only on Oatnote's
/// own copy of the mic and leaves the call app alone.
///
/// How it works, every 16 ms of audio:
/// 1. Both streams are split into 24 frequency bands.
/// 2. The delay between the call audio and its echo in the mic is found by lining up the two
///    spectrograms over the last few seconds.
/// 3. How loudly each frequency echoes (the coupling) is learned while the call is playing, as a
///    running average in dB of the mic-to-call ratio, skipping moments far louder than the echo
///    (the user talking), so their voice does not inflate it.
/// 4. Each frequency bin where the expected echo is about as loud as the mic is turned down, and
///    frames that are mostly echo are silenced, so the transcriber never hears the call twice.
///    Working per bin (31 Hz) keeps the user's voice when both talk at once, since two voices'
///    harmonics mostly land in different bins.
/// 5. What is removed is replaced with noise matching the mic's own background. Speech
///    recognition ignores level, so echo that is merely turned down, even by 50 dB, is still
///    transcribed; buried under background noise it is not.
///
/// Feed it with `pushReference` and `pushMicrophone` as buffers arrive; `pushMicrophone` returns the
/// cleaned mic audio that is ready, about a quarter second later. Not thread-safe: callers serialize.
public final class EchoSuppressor {
    public static let sampleRate: Double = 16_000
    static let frameSize = 512
    static let hop = 256
    static let binCount = frameSize / 2 + 1
    static let bandCount = 24
    /// Delays searched, in hops of 16 ms. Negative delays absorb timing error between the streams.
    static let minDelay = -15
    static let maxDelay = 45
    /// Frames of history kept for the delay search (about 4 seconds).
    static let historyFrames = 256
    /// Mic audio is held at most this long waiting for the matching call audio.
    static let maxWaitSeconds = 0.6

    /// Settings, exposed for tests and tuning.
    public struct Tuning: Sendable {
        /// Expected echo is multiplied by this before comparing with the mic.
        public var overestimate: Float = 2
        /// Lowest gain. Removed audio is replaced by background noise, so this can be zero.
        public var floor: Float = 0
        /// A frame whose energy is more than this share expected echo is turned down entirely.
        public var echoDominantShare: Float = 0.75
        /// Coupling assumed before any echo has been measured: high, so it starts by over-suppressing
        /// and falls within a second once the delay is found, rather than leaking echo while it rises.
        public var initialCoupling: Float = 10
        /// Share of the gap in dB the coupling closes per frame.
        public var couplingRate: Float = 0.05
        public init() {}
    }

    public var tuning: Tuning
    /// The echo delay found, in seconds, or nil while still searching.
    public var delaySeconds: Double? { delay.map { Double($0 * Self.hop) / Self.sampleRate } }

    // FFT
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private let window: [Float]
    private let bandOfBin: [Int]

    // Timeline: mic samples are numbered from 0; the reference is placed on the same numbering.
    private var micStartTime: TimeInterval?
    private var micTotal = 0
    private var mic: Ring
    private var nextFrame = 0
    private var refAnchor: Int?
    private var refWritten = 0
    private var refEnd = 0
    private var ref: Ring
    private var receivedReference = false

    // Per-frame band powers, kept by frame number.
    private var refBands: [[Float]]
    private var refBins: [[Float]]
    private var refLog: [[Float]]
    private var refBandFrame: [Int]
    private var nextRefFrame = 0
    private var micLog: [[Float]]
    private var micLogFrame: [Int]

    // Echo model
    private var delay: Int?
    private var candidateDelay: Int?
    private var coupling: [Float]
    private var previousEcho: [Float]
    private var previousGain: [Float]
    private let bins: Int = EchoSuppressor.binCount
    /// The mic's background noise power per bin, following its quietest moments.
    private var noiseFloor: [Float]?
    private var noiseSeed: UInt32 = 0x9E3779B9
    private var framesSinceDelaySearch = 0

    // Output
    private var overlap: [Float]

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
        let n = Self.frameSize
        forwardSetup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
        inverseSetup = vDSP_DFT_zrop_CreateSetup(forwardSetup, vDSP_Length(n), .INVERSE)!
        // Square-root Hann on both analysis and synthesis sums to one at 50% overlap.
        window = (0..<n).map { i in sqrt(0.5 - 0.5 * cos(2 * Float.pi * Float(i) / Float(n))) }
        bandOfBin = Self.makeBands()
        mic = Ring(capacity: Int(Self.sampleRate * 4))
        ref = Ring(capacity: Int(Self.sampleRate * 4))
        refBands = Array(repeating: Array(repeating: 0, count: Self.bandCount), count: Self.historyFrames)
        refBins = Array(repeating: Array(repeating: 0, count: Self.binCount), count: Self.historyFrames)
        refLog = Array(repeating: Array(repeating: -10, count: Self.bandCount), count: Self.historyFrames)
        refBandFrame = Array(repeating: -1, count: Self.historyFrames)
        micLog = Array(repeating: Array(repeating: 0, count: Self.bandCount), count: Self.historyFrames)
        micLogFrame = Array(repeating: -1, count: Self.historyFrames)
        coupling = Array(repeating: tuning.initialCoupling, count: Self.binCount)
        previousEcho = Array(repeating: 0, count: Self.binCount)
        previousGain = Array(repeating: 1, count: Self.binCount)
        overlap = Array(repeating: 0, count: Self.hop)
    }

    deinit {
        vDSP_DFT_DestroySetup(inverseSetup)
        vDSP_DFT_DestroySetup(forwardSetup)
    }

    /// Bands spaced evenly on the mel scale from 80 Hz to 8 kHz; bins below 80 Hz join the first.
    private static func makeBands() -> [Int] {
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        let low = mel(80), high = mel(sampleRate / 2)
        return (0..<binCount).map { bin in
            let f = Double(bin) * sampleRate / Double(frameSize)
            let position = (mel(max(f, 80)) - low) / (high - low)
            return min(bandCount - 1, max(0, Int(position * Double(bandCount))))
        }
    }

    // MARK: - Input

    /// Call audio as it arrives. `arrival` is when the buffer arrived, in seconds on any steady clock.
    public func pushReference(_ samples: [Float], arrival: TimeInterval) {
        guard let micStartTime, !samples.isEmpty else { return }
        receivedReference = true
        // Where this buffer starts on the mic's numbering, judged by when it arrived.
        let arrivalIndex = Int(((arrival - micStartTime) * Self.sampleRate).rounded()) - samples.count
        if let anchor = refAnchor {
            // Contiguous placement keeps the waveform intact; re-anchor only after a gap or drift.
            if abs(anchor + refWritten - arrivalIndex) > Int(0.15 * Self.sampleRate) {
                refAnchor = arrivalIndex
                refWritten = 0
            }
        } else {
            refAnchor = arrivalIndex
            refWritten = 0
        }
        let start = refAnchor! + refWritten
        refWritten += samples.count
        // Ignore audio from before the mic started or that is too old to matter.
        let oldest = max(0, micTotal - mic.capacity / 2)
        if start + samples.count <= oldest { return }
        guard start + samples.count > 0 else { return }
        if start > refEnd { ref.zero(from: refEnd, to: start) }
        ref.write(samples, at: start)
        refEnd = max(refEnd, start + samples.count)
        computeReferenceFrames()
    }

    /// Mic audio as it arrives. Returns cleaned audio that is ready, possibly none.
    public func pushMicrophone(_ samples: [Float], arrival: TimeInterval) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let expectedStart = arrival - Double(samples.count) / Self.sampleRate
        if let start = micStartTime {
            // A restart or dropped audio breaks the mapping from samples to time: start it again.
            let mapped = start + Double(micTotal) / Self.sampleRate
            if abs(mapped - expectedStart) > 0.15 {
                micStartTime = expectedStart - Double(micTotal) / Self.sampleRate
                refAnchor = nil
            }
        } else {
            micStartTime = expectedStart
        }
        mic.write(samples, at: micTotal)
        micTotal += samples.count
        return processReadyFrames()
    }

    /// Mic audio held back waiting for call audio, processed now with whatever reference exists.
    public func flush() -> [Float] {
        processReadyFrames(force: true)
    }

    // MARK: - Frames

    private func computeReferenceFrames() {
        while nextRefFrame * Self.hop + Self.frameSize <= refEnd {
            let frame = nextRefFrame
            nextRefFrame += 1
            let start = frame * Self.hop
            let slot = frame % Self.historyFrames
            // Frames from before the reference started, or long gone from the buffer, stay silent.
            let analysis = start >= max(0, refEnd - ref.capacity)
                ? bandPowers(of: ref.read(from: start, count: Self.frameSize))
                : (bands: Array(repeating: 0, count: Self.bandCount), bins: Array(repeating: 0, count: Self.binCount), real: [], imag: [])
            let bands = analysis.bands
            refBands[slot] = bands
            refBins[slot] = analysis.bins
            refLog[slot] = bands.map { log10($0 + 1e-7) }
            refBandFrame[slot] = frame
        }
    }

    private func referenceBands(_ frame: Int) -> [Float]? {
        guard frame >= 0 else { return nil }
        let slot = frame % Self.historyFrames
        return refBandFrame[slot] == frame ? refBands[slot] : nil
    }

    private func processReadyFrames(force: Bool = false) -> [Float] {
        var output: [Float] = []
        while (nextFrame * Self.hop + Self.frameSize) <= micTotal {
            let frame = nextFrame
            let waited = Double(micTotal - (frame * Self.hop + Self.frameSize)) / Self.sampleRate
            let lookaheadReady = nextRefFrame > frame - Self.minDelay
            guard force || lookaheadReady || !receivedReference || waited > Self.maxWaitSeconds else { break }
            nextFrame += 1
            output += processFrame(frame)
        }
        return output
    }

    private func processFrame(_ frame: Int) -> [Float] {
        let n = Self.frameSize
        var (micBands, micBins, real, imag) = bandPowers(of: mic.read(from: frame * Self.hop, count: n))

        let slot = frame % Self.historyFrames
        micLog[slot] = micBands.map { log10($0 + 1e-7) }
        micLogFrame[slot] = frame

        framesSinceDelaySearch += 1
        if framesSinceDelaySearch >= 16 {
            framesSinceDelaySearch = 0
            searchDelay(at: frame)
        }

        let gains = binGains(frame: frame, micBands: micBands, micBins: micBins)
        let noise = trackNoiseFloor(micBins)
        // DC and Nyquist share the first packed slot; leave them out of the comfort noise.
        real[0] *= gains[0]
        imag[0] *= gains[Self.binCount - 1]
        for bin in 1..<(n / 2) {
            let fill = (1 - gains[bin]) * sqrt(noise[bin])
            let phase = randomPhase()
            real[bin] = real[bin] * gains[bin] + fill * cos(phase)
            imag[bin] = imag[bin] * gains[bin] + fill * sin(phase)
        }
        return synthesize(real: &real, imag: &imag)
    }

    /// Falls quickly to quieter levels and rises about 0.5 dB a second, so it settles on the
    /// background between words rather than on speech.
    private func trackNoiseFloor(_ micBins: [Float]) -> [Float] {
        guard var floor = noiseFloor else {
            noiseFloor = micBins
            return micBins
        }
        for b in 0..<bins {
            floor[b] = micBins[b] < floor[b] ? 0.9 * floor[b] + 0.1 * micBins[b] : floor[b] * 1.002
        }
        noiseFloor = floor
        return floor
    }

    private func randomPhase() -> Float {
        noiseSeed = noiseSeed &* 1_664_525 &+ 1_013_904_223
        return Float(noiseSeed >> 8) / Float(1 << 24) * 2 * Float.pi
    }

    /// Band and bin powers of a windowed frame, and its packed spectrum (DC and Nyquist share slot 0).
    private func bandPowers(of samples: [Float]) -> (bands: [Float], bins: [Float], real: [Float], imag: [Float]) {
        let n = Self.frameSize
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(n))
        var evens = [Float](repeating: 0, count: n / 2)
        var odds = [Float](repeating: 0, count: n / 2)
        for i in 0..<(n / 2) {
            evens[i] = windowed[2 * i]
            odds[i] = windowed[2 * i + 1]
        }
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        vDSP_DFT_Execute(forwardSetup, evens, odds, &real, &imag)

        var bins = [Float](repeating: 0, count: Self.binCount)
        bins[0] = real[0] * real[0]
        bins[Self.binCount - 1] = imag[0] * imag[0]
        for bin in 1..<(n / 2) {
            bins[bin] = real[bin] * real[bin] + imag[bin] * imag[bin]
        }
        var bands = [Float](repeating: 0, count: Self.bandCount)
        for bin in 0..<Self.binCount { bands[bandOfBin[bin]] += bins[bin] }
        return (bands, bins, real, imag)
    }

    private func synthesize(real: inout [Float], imag: inout [Float]) -> [Float] {
        let n = Self.frameSize
        var evens = [Float](repeating: 0, count: n / 2)
        var odds = [Float](repeating: 0, count: n / 2)
        vDSP_DFT_Execute(inverseSetup, real, imag, &evens, &odds)
        // A forward and inverse pass scales by 2n.
        let scale = 1 / Float(2 * n)
        var samples = [Float](repeating: 0, count: n)
        for i in 0..<(n / 2) {
            samples[2 * i] = evens[i] * scale * window[2 * i]
            samples[2 * i + 1] = odds[i] * scale * window[2 * i + 1]
        }
        var out = [Float](repeating: 0, count: Self.hop)
        for i in 0..<Self.hop {
            out[i] = overlap[i] + samples[i]
            overlap[i] = samples[Self.hop + i]
        }
        return out
    }

    // MARK: - Echo model

    private func referenceBins(_ frame: Int) -> [Float]? {
        guard frame >= 0 else { return nil }
        let slot = frame % Self.historyFrames
        return refBandFrame[slot] == frame ? refBins[slot] : nil
    }

    private func binGains(frame: Int, micBands: [Float], micBins: [Float]) -> [Float] {
        var reference = [Float](repeating: 0, count: bins)
        // The echo smears over neighbouring frames, so take the loudest of three. Until the delay
        // is known, assume any recent call audio may be echoing.
        let delays = delay.map { ($0 - 1)...($0 + 1) } ?? Self.minDelay...Self.maxDelay
        for d in delays {
            guard let r = referenceBins(frame - d) else { continue }
            for b in 0..<bins { reference[b] = max(reference[b], r[b]) }
        }
        if let delay, let aligned = referenceBins(frame - delay) {
            learnCoupling(mic: micBins, reference: aligned)
        }

        var echo = [Float](repeating: 0, count: bins)
        var echoEnergy: Float = 0, micEnergy: Float = 0
        // A tone spreads over neighbouring bins, so take the loudest of three.
        var spread = reference
        for b in 1..<(bins - 1) { spread[b] = max(reference[b - 1], reference[b], reference[b + 1]) }
        for b in 0..<bins {
            // Room reverb keeps the echo going a little after the call audio stops.
            echo[b] = max(coupling[b] * spread[b], previousEcho[b] * 0.6)
            echoEnergy += min(echo[b], micBins[b])
            micEnergy += micBins[b]
        }
        previousEcho = echo

        let mostlyEcho = micEnergy > 0 && echoEnergy > tuning.echoDominantShare * micEnergy
        var gains = [Float](repeating: 1, count: bins)
        for b in 0..<bins {
            var g: Float = 1
            if mostlyEcho {
                g = tuning.floor
            } else if micBins[b] > 0 {
                g = max(tuning.floor, 1 - tuning.overestimate * echo[b] / micBins[b])
            }
            // Turn down at once, come back up over a few frames.
            gains[b] = min(g, 0.5 * previousGain[b] + 0.5 * g)
        }
        previousGain = gains
        return gains
    }

    /// Averages the mic-to-call ratio of each bin in dB while the call is playing. A ratio more
    /// than 9 dB above the average is most likely the user talking, so it only nudges the average
    /// up slowly, which still lets a much louder speaker volume be picked up over a minute or so.
    private func learnCoupling(mic micBins: [Float], reference: [Float]) {
        let total = reference.reduce(0, +)
        guard total > 1e-4 else { return }
        for b in 0..<bins where reference[b] > total * 1e-4 {
            let ratio = max(micBins[b] / reference[b], 1e-6)
            if ratio > coupling[b] * 8 {
                coupling[b] *= 1.002
            } else {
                coupling[b] *= pow(ratio / coupling[b], tuning.couplingRate)
            }
            coupling[b] = min(100, max(1e-6, coupling[b]))
        }
    }

    /// Lines up the mic and call spectrograms over the history and picks the best-matching delay.
    private func searchDelay(at frame: Int) {
        let bands = Self.bandCount
        let first = frame - Self.historyFrames + Self.maxDelay + 1
        var micFrames: [[Float]] = []
        var frames: [Int] = []
        for f in max(0, first)...frame {
            let slot = f % Self.historyFrames
            guard micLogFrame[slot] == f else { continue }
            micFrames.append(micLog[slot])
            frames.append(f)
        }
        guard frames.count >= 120 else { return }

        // Match frame-to-frame changes in level rather than levels: onsets and offsets give a
        // sharp peak at the true delay, and steady silence or background adds nothing.
        func refLogRow(_ f: Int) -> [Float]? {
            let slot = f % Self.historyFrames
            return f >= 0 && refBandFrame[slot] == f ? refLog[slot] : nil
        }
        var micChanges: [[Float]] = Array(repeating: Array(repeating: 0, count: bands), count: frames.count)
        for i in 1..<frames.count where frames[i] == frames[i - 1] + 1 {
            for k in 0..<bands { micChanges[i][k] = micFrames[i][k] - micFrames[i - 1][k] }
        }
        var micNorm: Float = 0
        for row in micChanges { for v in row { micNorm += v * v } }

        var best: (delay: Int, score: Float) = (0, -1)
        var scores: [Float] = []
        for d in Self.minDelay...Self.maxDelay {
            var cross: Float = 0, refNorm: Float = 0
            var active = 0
            for i in 1..<frames.count {
                let f = frames[i] - d
                guard let now = refLogRow(f) else { continue }
                if refBands[f % Self.historyFrames].reduce(0, +) > 1e-4 { active += 1 }
                guard let before = refLogRow(f - 1) else { continue }
                for k in 0..<bands {
                    let change = now[k] - before[k]
                    cross += micChanges[i][k] * change
                    refNorm += change * change
                }
            }
            guard active >= frames.count / 5 else { scores.append(0); continue }
            let score = cross / max(sqrt(micNorm * refNorm), 1e-9)
            scores.append(score)
            if score > best.score { best = (d, score) }
        }
        let median = scores.sorted()[scores.count / 2]
        guard best.score > 0.2, best.score - median > 0.08 else { return }
        guard let current = delay else {
            delay = best.delay
            return
        }
        // Neighbouring delays are drift; take them. The user talking over the call can make a
        // wrong delay look best for a moment, so a jump must clearly beat the current delay twice.
        if abs(best.delay - current) <= 1 {
            delay = best.delay
            candidateDelay = nil
            return
        }
        let currentScore = scores[current - Self.minDelay]
        guard best.score > currentScore + 0.15 else {
            candidateDelay = nil
            return
        }
        if candidateDelay == best.delay {
            delay = best.delay
            candidateDelay = nil
        } else {
            candidateDelay = best.delay
        }
    }
}

/// A fixed-size sample buffer addressed by absolute sample number.
private struct Ring {
    let capacity: Int
    private var storage: [Float]

    init(capacity: Int) {
        self.capacity = capacity
        storage = Array(repeating: 0, count: capacity)
    }

    mutating func write(_ samples: [Float], at start: Int) {
        for (i, sample) in samples.enumerated() where start + i >= 0 {
            storage[(start + i) % capacity] = sample
        }
    }

    mutating func zero(from start: Int, to end: Int) {
        guard end > start else { return }
        for i in max(start, end - capacity, 0)..<end {
            storage[i % capacity] = 0
        }
    }

    func read(from start: Int, count: Int) -> [Float] {
        (0..<count).map { start + $0 >= 0 ? storage[(start + $0) % capacity] : 0 }
    }
}

/// Runs an `EchoSuppressor` on live capture buffers, on its own queue so neither capture waits.
///
/// While `isEnabled` is false the mic passes straight through. Turning it on starts a fresh model,
/// since the echo delay and loudness differ between the raw and voice-processed mic.
public final class LiveEchoSuppressor: @unchecked Sendable {
    private static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: EchoSuppressor.sampleRate, channels: 1, interleaved: false
    )!

    private let queue = DispatchQueue(label: "com.oatnote.echo-suppressor", qos: .userInitiated)
    private let micConverter = PCMBufferConverter(targetFormat: LiveEchoSuppressor.format)
    private let referenceConverter = PCMBufferConverter(targetFormat: LiveEchoSuppressor.format)
    private let onMicrophone: @Sendable (AVAudioPCMBuffer) -> Void
    // Only touched on `queue`.
    private var suppressor: EchoSuppressor?

    /// `onMicrophone` receives the mic audio to transcribe, in order, on the suppressor's queue.
    public init(onMicrophone: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.onMicrophone = onMicrophone
    }

    public func pushReference(_ buffer: AVAudioPCMBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        guard let samples = Self.samples(of: buffer, converter: referenceConverter) else { return }
        queue.async { [self] in
            suppressor?.pushReference(samples, arrival: arrival)
        }
    }

    /// `enabled` says whether echo may reach the mic right now (speakers, raw mic, call audio captured).
    public func pushMicrophone(_ buffer: AVAudioPCMBuffer, enabled: Bool) {
        let arrival = ProcessInfo.processInfo.systemUptime
        nonisolated(unsafe) let original = buffer
        let samples = enabled ? Self.samples(of: buffer, converter: micConverter) : nil
        queue.async { [self] in
            guard enabled, let samples else {
                if let suppressor { emit(suppressor.flush()) }
                suppressor = nil
                onMicrophone(original)
                return
            }
            let active = suppressor ?? EchoSuppressor()
            suppressor = active
            emit(active.pushMicrophone(samples, arrival: arrival))
        }
    }

    /// Delivers whatever audio is still held back. Call before stopping the transcriber.
    public func flush() {
        queue.sync {
            if let suppressor { emit(suppressor.flush()) }
            suppressor = nil
        }
    }

    private func emit(_ samples: [Float]) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        onMicrophone(buffer)
    }

    private static func samples(of buffer: AVAudioPCMBuffer, converter: PCMBufferConverter) -> [Float]? {
        guard let converted = try? converter.convert(buffer), let channel = converted.floatChannelData?[0],
              converted.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    }
}
