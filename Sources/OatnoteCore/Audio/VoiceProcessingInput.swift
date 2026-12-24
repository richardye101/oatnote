import AudioToolbox
import AVFoundation
import Foundation

/// Microphone input through Apple's voice-processing I/O unit.
///
/// Voice processing cancels whatever the Mac is playing through its speakers, including the call
/// audio from Teams, Zoom or a browser. Without it, a meeting on laptop speakers reaches the mic a
/// second time and gets transcribed twice. It also levels the user's voice.
///
/// The unit's output side only renders silence: it exists because the echo canceller needs it.
final class VoiceProcessingInput: @unchecked Sendable {
    static let sampleRate: Double = 48_000
    private static let maxFrames: UInt32 = 4096

    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: VoiceProcessingInput.sampleRate,
        channels: 1,
        interleaved: false
    )!
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: Int(VoiceProcessingInput.maxFrames))
    private let deliveryQueue = DispatchQueue(label: "com.oatnote.microphone.voice-processing")
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private var unit: AudioUnit?

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.onBuffer = onBuffer
    }

    deinit {
        stop()
        scratch.deallocate()
    }

    func start() throws {
        guard unit == nil else { return }
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_VoiceProcessingIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw VoiceProcessingError.failed("find voice processing unit", -1)
        }
        var newUnit: AudioUnit?
        try check(AudioComponentInstanceNew(component, &newUnit), "create voice processing unit")
        guard let newUnit else { throw VoiceProcessingError.failed("create voice processing unit", -1) }

        do {
            try configure(newUnit)
            unit = newUnit
            try check(AudioUnitInitialize(newUnit), "initialize voice processing")
            try check(AudioOutputUnitStart(newUnit), "start voice processing")
        } catch {
            AudioUnitUninitialize(newUnit)
            AudioComponentInstanceDispose(newUnit)
            unit = nil
            throw error
        }
    }

    func stop() {
        guard let unit else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }

    private func configure(_ unit: AudioUnit) throws {
        var on: UInt32 = 1
        let uint32Size = UInt32(MemoryLayout<UInt32>.size)
        try check(
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, uint32Size),
            "enable microphone input"
        )
        try check(
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &on, uint32Size),
            "enable echo reference output"
        )

        // Keep Teams, Zoom and everything else at full volume while recording.
        var ducking = AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: false, mDuckingLevel: .min)
        try check(
            AudioUnitSetProperty(
                unit, kAUVoiceIOProperty_OtherAudioDuckingConfiguration, kAudioUnitScope_Global, 0,
                &ducking, UInt32(MemoryLayout.size(ofValue: ducking))
            ),
            "turn off ducking"
        )

        var maxFrames = Self.maxFrames
        try check(
            AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, uint32Size),
            "set maximum frames"
        )

        var streamFormat = format.streamDescription.pointee
        let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &streamFormat, formatSize),
            "set microphone format"
        )
        try check(
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &streamFormat, formatSize),
            "set output format"
        )

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callbackSize = UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        var silence = AURenderCallbackStruct(inputProc: renderSilence, inputProcRefCon: nil)
        try check(
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &silence, callbackSize),
            "set output callback"
        )
        var input = AURenderCallbackStruct(inputProc: microphoneInputAvailable, inputProcRefCon: context)
        try check(
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 1, &input, callbackSize),
            "set input callback"
        )
    }

    /// Runs on the audio I/O thread: pulls the processed mic samples and hands a copy to `onBuffer`
    /// on a serial queue, so the order is kept and the I/O thread is not held up.
    fileprivate func pullInput(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp: UnsafePointer<AudioTimeStamp>,
        bus: UInt32,
        frames: UInt32
    ) -> OSStatus {
        guard let unit, frames > 0, frames <= Self.maxFrames else { return noErr }
        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: scratch)
        )
        let status = AudioUnitRender(unit, flags, timeStamp, bus, frames, &bufferList)
        guard status == noErr, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { return status }
        buffer.frameLength = frames
        channel.update(from: scratch, count: Int(frames))
        nonisolated(unsafe) let delivered = buffer
        deliveryQueue.async { [onBuffer] in onBuffer(delivered) }
        return noErr
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw VoiceProcessingError.failed(step, status) }
    }
}

enum VoiceProcessingError: LocalizedError {
    case failed(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .failed(let step, let status): return "Could not \(step) (\(status))."
        }
    }
}

private func microphoneInputAvailable(
    refCon: UnsafeMutableRawPointer,
    flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    timeStamp: UnsafePointer<AudioTimeStamp>,
    bus: UInt32,
    frames: UInt32,
    data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    let input = Unmanaged<VoiceProcessingInput>.fromOpaque(refCon).takeUnretainedValue()
    return input.pullInput(flags: flags, timeStamp: timeStamp, bus: bus, frames: frames)
}

private func renderSilence(
    refCon: UnsafeMutableRawPointer,
    flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    timeStamp: UnsafePointer<AudioTimeStamp>,
    bus: UInt32,
    frames: UInt32,
    data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    if let data {
        for buffer in UnsafeMutableAudioBufferListPointer(data) {
            if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
        }
    }
    flags.pointee.insert(.unitRenderAction_OutputIsSilence)
    return noErr
}
