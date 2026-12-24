import AVFoundation
import CoreAudio
import Foundation
import OSLog

public enum SystemAudioTapError: LocalizedError {
    case failedToCreateTap(OSStatus)
    case failedToReadTapFormat(OSStatus)
    case invalidTapFormat
    case failedToCreateAggregateDevice(OSStatus)
    case failedToCreateIOProc(OSStatus)
    case failedToStartDevice(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .failedToCreateTap(let status):
            return "Could not create system audio tap (OSStatus \(status)). Check System Settings > Privacy & Security > Screen & System Audio Recording."
        case .failedToReadTapFormat(let status):
            return "Could not read system audio tap format (OSStatus \(status))."
        case .invalidTapFormat:
            return "System audio tap returned an unsupported audio format."
        case .failedToCreateAggregateDevice(let status):
            return "Could not create private audio aggregate device (OSStatus \(status))."
        case .failedToCreateIOProc(let status):
            return "Could not register system audio callback (OSStatus \(status))."
        case .failedToStartDevice(let status):
            return "Could not start system audio capture device (OSStatus \(status))."
        }
    }
}

/// Captures system audio directly via macOS Core Audio Process Taps (no virtual audio driver,
/// no meeting bot, and no full Screen Recording permission required).
public final class SystemAudioTapCapture: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.oatnote.app", category: "SystemAudioTap")
    private let lock = NSLock()
    private let callbackQueue = DispatchQueue(label: "com.oatnote.system-audio-tap", qos: .userInteractive)
    /// Device-change handling runs here, never on `callbackQueue`: tearing down the device waits for the IOProc queue.
    private let controlQueue = DispatchQueue(label: "com.oatnote.system-audio-tap.control", qos: .userInitiated)

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    /// The format buffers actually arrive in. The tap reports its own rate (often 48 kHz), but the
    /// aggregate device clocks at the output device's rate (16 kHz for a Bluetooth headset in call mode),
    /// and that rate can change mid-recording, so it is tracked separately and updated on change.
    private let formatLock = NSLock()
    private var deliveryFormat: AVAudioFormat?
    private var tapStreamDescription = AudioStreamBasicDescription()
    private var sampleRateListener: AudioObjectPropertyListenerBlock?
    private static let nominalSampleRateAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    /// The tap's aggregate device is clocked by the output device that was the default when it was built.
    /// If that device goes away (headset disconnected) or the default output switches, the capture is
    /// rebuilt on the new default output so call audio keeps flowing.
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private static let defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    /// Called after the capture is rebuilt on a different output device.
    public var onDeviceChanged: (@Sendable () -> Void)?

    public init() {}

    public func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try lock.withLock {
            guard !isRunning else { return }
            try startLocked(onBuffer: onBuffer)
            self.onBuffer = onBuffer

            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleDefaultOutputChange()
            }
            var address = Self.defaultOutputAddress
            if AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, controlQueue, listener
            ) == noErr {
                self.defaultOutputListener = listener
            }
        }
    }

    private func handleDefaultOutputChange() {
        // Give the new device (often a Bluetooth headset changing profiles) a moment to settle.
        Thread.sleep(forTimeInterval: 0.5)
        let rebuilt: Bool = lock.withLock {
            guard isRunning, let onBuffer else { return false }
            teardownLocked()
            for attempt in 0..<5 {
                do {
                    try startLocked(onBuffer: onBuffer)
                    return true
                } catch {
                    logger.warning("System audio rebuild attempt \(attempt + 1, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    Thread.sleep(forTimeInterval: 0.4)
                }
            }
            return false
        }
        if rebuilt {
            logger.info("System audio capture moved to the new default output device")
            onDeviceChanged?()
        } else {
            logger.error("System audio capture could not restart after an output device change")
        }
    }

    private func startLocked(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
            do {
                let excludedProcesses = selfProcessObjectID().map { [$0] } ?? []
                let tapDescription = CATapDescription(monoGlobalTapButExcludeProcesses: excludedProcesses)
                tapDescription.name = "Oatnote System Audio Tap"
                tapDescription.isPrivate = true
                tapDescription.muteBehavior = .unmuted

                var createdTapID: AudioObjectID = kAudioObjectUnknown
                let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
                guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
                    throw SystemAudioTapError.failedToCreateTap(tapStatus)
                }
                self.tapID = createdTapID

                var streamDesc = AudioStreamBasicDescription()
                var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                var formatAddress = AudioObjectPropertyAddress(
                    mSelector: kAudioTapPropertyFormat,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                let fmtStatus = AudioObjectGetPropertyData(createdTapID, &formatAddress, 0, nil, &propSize, &streamDesc)
                guard fmtStatus == noErr else {
                    throw SystemAudioTapError.failedToReadTapFormat(fmtStatus)
                }
                guard AVAudioFormat(streamDescription: &streamDesc) != nil else {
                    throw SystemAudioTapError.invalidTapFormat
                }
                self.tapStreamDescription = streamDesc

                let tapUID = tapDescription.uuid.uuidString
                let aggregateUID = "com.oatnote.aggregate.\(UUID().uuidString)"
                var aggregateDict: [String: Any] = [
                    kAudioAggregateDeviceNameKey: "Oatnote System Tap Aggregate",
                    kAudioAggregateDeviceUIDKey: aggregateUID,
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceTapAutoStartKey: true,
                    kAudioAggregateDeviceTapListKey: [
                        [
                            kAudioSubTapDriftCompensationKey: true,
                            kAudioSubTapUIDKey: tapUID
                        ]
                    ]
                ]

                if let defaultOutputUID = defaultOutputDeviceUID() {
                    aggregateDict[kAudioAggregateDeviceMainSubDeviceKey] = defaultOutputUID
                    aggregateDict[kAudioAggregateDeviceSubDeviceListKey] = [
                        [kAudioSubDeviceUIDKey: defaultOutputUID]
                    ]
                }

                var createdAggregateID: AudioObjectID = kAudioObjectUnknown
                let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDict as CFDictionary, &createdAggregateID)
                guard aggStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
                    throw SystemAudioTapError.failedToCreateAggregateDevice(aggStatus)
                }
                self.aggregateDeviceID = createdAggregateID

                refreshDeliveryFormat()
                let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    self?.refreshDeliveryFormat()
                }
                var rateAddress = Self.nominalSampleRateAddress
                if AudioObjectAddPropertyListenerBlock(
                    createdAggregateID, &rateAddress, callbackQueue, listener
                ) == noErr {
                    self.sampleRateListener = listener
                }

                let bytesPerFrame = max(1, Int(streamDesc.mBytesPerFrame))
                var createdIOProcID: AudioDeviceIOProcID?
                let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
                    &createdIOProcID,
                    createdAggregateID,
                    callbackQueue
                ) { [weak self] _, inInputData, _, _, _ in
                    guard let format = self?.currentDeliveryFormat(),
                          let pcmBuffer = Self.copyAudioBufferList(
                            inInputData,
                            format: format,
                            bytesPerFrame: bytesPerFrame
                          ) else {
                        return
                    }
                    onBuffer(pcmBuffer)
                }
                guard ioStatus == noErr, let createdIOProcID else {
                    throw SystemAudioTapError.failedToCreateIOProc(ioStatus)
                }
                self.ioProcID = createdIOProcID

                let startStatus = AudioDeviceStart(createdAggregateID, createdIOProcID)
                guard startStatus == noErr else {
                    throw SystemAudioTapError.failedToStartDevice(startStatus)
                }

                self.isRunning = true
                let started = currentDeliveryFormat()
                logger.info("System audio tap started: tap reports \(streamDesc.mSampleRate, privacy: .public) Hz, device delivers \(started?.sampleRate ?? 0, privacy: .public) Hz, \(started?.channelCount ?? 0, privacy: .public) ch")
            } catch {
                teardownLocked()
                throw error
            }
    }

    public func stop() {
        lock.withLock {
            if let defaultOutputListener {
                var address = Self.defaultOutputAddress
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, controlQueue, defaultOutputListener
                )
                self.defaultOutputListener = nil
            }
            onBuffer = nil
            teardownLocked()
        }
    }

    private func teardownLocked() {
        if let sampleRateListener, aggregateDeviceID != kAudioObjectUnknown {
            var rateAddress = Self.nominalSampleRateAddress
            AudioObjectRemovePropertyListenerBlock(
                aggregateDeviceID, &rateAddress, callbackQueue, sampleRateListener
            )
            self.sampleRateListener = nil
        }
        if let ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        isRunning = false
    }

    /// Builds the buffer format from the tap's sample layout and the device's actual clock rate.
    public static func makeDeliveryFormat(
        tapFormat: AudioStreamBasicDescription,
        deviceSampleRate: Float64?
    ) -> AVAudioFormat? {
        var desc = tapFormat
        if let deviceSampleRate, deviceSampleRate > 0 {
            desc.mSampleRate = deviceSampleRate
        }
        return AVAudioFormat(streamDescription: &desc)
    }

    private func currentDeliveryFormat() -> AVAudioFormat? {
        formatLock.withLock { deliveryFormat }
    }

    private func refreshDeliveryFormat() {
        let deviceID = aggregateDeviceID
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var rateAddress = Self.nominalSampleRateAddress
        let status = deviceID == kAudioObjectUnknown ? kAudioHardwareBadObjectError :
            AudioObjectGetPropertyData(deviceID, &rateAddress, 0, nil, &size, &rate)
        let format = Self.makeDeliveryFormat(
            tapFormat: tapStreamDescription,
            deviceSampleRate: status == noErr ? rate : nil
        )
        let previous = formatLock.withLock { () -> Double? in
            let old = deliveryFormat?.sampleRate
            deliveryFormat = format
            return old
        }
        if let format, previous != format.sampleRate {
            logger.info("System audio delivery rate now \(format.sampleRate, privacy: .public) Hz")
        }
    }

    private func selfProcessObjectID() -> AudioObjectID? {
        (try? AudioHardwareSystem.shared.process(for: getpid()))?.id
    }

    private func defaultOutputDeviceUID() -> String? {
        try? AudioHardwareSystem.shared.defaultOutputDevice?.uid
    }

    /// Copies the tap's samples out of the aggregate device's input.
    ///
    /// The aggregate lists its sub-device's input streams ahead of the tap. The output device
    /// normally has none, but while voice processing runs (Oatnote's echo cancellation, or another
    /// app's) the built-in speakers expose a 6-channel stream, so the tap's buffers are taken from
    /// the end of the list rather than the start.
    public static func copyAudioBufferList(
        _ bufferListPtr: UnsafePointer<AudioBufferList>,
        format: AVAudioFormat,
        bytesPerFrame: Int
    ) -> AVAudioPCMBuffer? {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        let tapBufferCount = format.isInterleaved ? 1 : Int(format.channelCount)
        guard bufferList.count >= tapBufferCount else { return nil }
        let tapBuffers = Array(bufferList.suffix(tapBufferCount))
        guard let firstBuffer = tapBuffers.first, firstBuffer.mDataByteSize > 0 else {
            return nil
        }

        let frameCount = AVAudioFrameCount(Int(firstBuffer.mDataByteSize) / bytesPerFrame)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return nil
        }
        pcmBuffer.frameLength = frameCount

        let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let copyCount = min(tapBuffers.count, dstList.count)
        for idx in 0..<copyCount {
            guard let srcData = tapBuffers[idx].mData, let dstData = dstList[idx].mData else { continue }
            let byteCount = min(Int(tapBuffers[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
            if byteCount > 0 {
                memcpy(dstData, srcData, byteCount)
                dstList[idx].mDataByteSize = UInt32(byteCount)
            }
        }
        return pcmBuffer
    }

    deinit {
        stop()
    }
}
