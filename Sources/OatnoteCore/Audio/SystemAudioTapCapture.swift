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

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    public init() {}

    public func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try lock.withLock {
            guard !isRunning else { return }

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
                guard let avFormat = AVAudioFormat(streamDescription: &streamDesc) else {
                    throw SystemAudioTapError.invalidTapFormat
                }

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

                let bytesPerFrame = max(1, Int(streamDesc.mBytesPerFrame))
                var createdIOProcID: AudioDeviceIOProcID?
                let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
                    &createdIOProcID,
                    createdAggregateID,
                    callbackQueue
                ) { _, inInputData, _, _, _ in
                    guard let pcmBuffer = Self.copyAudioBufferList(
                        inInputData,
                        format: avFormat,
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
                logger.info("System audio tap started at \(avFormat.sampleRate, privacy: .public) Hz, \(avFormat.channelCount, privacy: .public) ch")
            } catch {
                teardownLocked()
                throw error
            }
        }
    }

    public func stop() {
        lock.withLock {
            teardownLocked()
        }
    }

    private func teardownLocked() {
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

    private func selfProcessObjectID() -> AudioObjectID? {
        (try? AudioHardwareSystem.shared.process(for: getpid()))?.id
    }

    private func defaultOutputDeviceUID() -> String? {
        try? AudioHardwareSystem.shared.defaultOutputDevice?.uid
    }

    private static func copyAudioBufferList(
        _ bufferListPtr: UnsafePointer<AudioBufferList>,
        format: AVAudioFormat,
        bytesPerFrame: Int
    ) -> AVAudioPCMBuffer? {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        guard let firstBuffer = bufferList.first, firstBuffer.mDataByteSize > 0 else {
            return nil
        }

        let frameCount = AVAudioFrameCount(Int(firstBuffer.mDataByteSize) / bytesPerFrame)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return nil
        }
        pcmBuffer.frameLength = frameCount

        let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let copyCount = min(bufferList.count, dstList.count)
        for idx in 0..<copyCount {
            guard let srcData = bufferList[idx].mData, let dstData = dstList[idx].mData else { continue }
            let byteCount = min(Int(bufferList[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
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
