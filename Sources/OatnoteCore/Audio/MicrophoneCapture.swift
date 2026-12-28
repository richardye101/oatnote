import AVFoundation
import CoreAudio
import Foundation
import OSLog

public enum MicrophoneCaptureError: LocalizedError {
    case permissionDenied
    case invalidInputFormat

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone permission is required to record your voice."
        case .invalidInputFormat:
            return "No active microphone input format was found."
        }
    }
}

/// Captures microphone audio and forwards PCM buffers to a callback.
///
/// With `echoCancellation` on (the default) and sound coming out of speakers, the mic goes through
/// Apple's voice processing, which removes the call audio the speakers play back into the mic (see
/// `VoiceProcessingInput`). With headphones there is no echo to remove, and voice processing makes
/// other audio slightly quieter, so the raw mic is captured through `AVAudioEngine` instead. The
/// choice is made again whenever the default input or output device, or the built-in output's
/// speakers/headphones jack, changes. If voice processing cannot start, the raw mic is used.
///
/// Voice processing also turns every other app's mic down by about 40 dB, so in a Teams or Zoom
/// call the other side could barely hear the user. Whenever another app is using the mic, the raw
/// mic is used instead, checked once a second while recording.
///
/// For the raw mic, when the input device changes mid-recording (a Bluetooth headset connects, disconnects, or switches
/// into call mode), `AVAudioEngine` stops itself and posts `AVAudioEngineConfigurationChange`.
/// The capture listens for that and restarts on the new default input so recording keeps going.
public final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var isRunning = false
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var configObserver: NSObjectProtocol?
    private var voiceInput: VoiceProcessingInput?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    /// The output device whose data source (speakers or headphone jack) is being watched.
    private var watchedOutputDevice = AudioObjectID(kAudioObjectUnknown)
    /// Only touched on `deviceQueue`.
    private var pendingReconcile: DispatchWorkItem?
    /// Checks once a second whether another app has started or stopped using the mic.
    private var micUsersTimer: DispatchSourceTimer?
    /// Seconds in a row that voice processing could have run but didn't. Only touched on `deviceQueue`.
    private var idleChecks = 0
    private let deviceQueue = DispatchQueue(label: "com.oatnote.microphone.devices")
    /// Core Audio calls the listener here. It never takes `lock`, so removing the listener while
    /// holding `lock` cannot deadlock against a callback in flight.
    private let listenerQueue = DispatchQueue(label: "com.oatnote.microphone.device-listener")
    private let logger = Logger(subsystem: "com.oatnote.app", category: "MicrophoneCapture")

    /// Called after the capture restarts on a different input device.
    public var onDeviceChanged: (@Sendable () -> Void)?

    /// Cancel speaker echo with voice processing while sound plays through speakers. Read when capture starts.
    public var echoCancellation: Bool

    /// True while the mic is going through voice processing rather than raw.
    public var isEchoCancelling: Bool { lock.withLock { voiceInput != nil } }

    /// True while the raw mic is recording and sound is playing through speakers, so call audio can
    /// echo into it. `RecordingSession` removes that echo itself (see `EchoSuppressor`).
    public var mayHearSpeakers: Bool { lock.withLock { voiceInput == nil && outputCanEcho } }
    /// Whether the current output is speakers. Refreshed on device changes and once a second.
    private var outputCanEcho = false

    public init(echoCancellation: Bool = true) {
        self.echoCancellation = echoCancellation
    }

    public static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public static var hasPermission: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try lock.withLock {
            guard !isRunning else { return }
            self.onBuffer = onBuffer
            outputCanEcho = Self.currentOutputCanEcho()
            if !(echoCancellation && Self.voiceProcessingSuitsCurrentState() && startVoiceProcessingLocked()) {
                try startEngineLocked()
            }
            isRunning = true

            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self] _ in
                self?.handleConfigurationChange()
            }
            if echoCancellation {
                addDeviceListenersLocked()
                startMicUsersTimerLocked()
            }
        }
    }

    public func stop() {
        lock.withLock {
            if let configObserver {
                NotificationCenter.default.removeObserver(configObserver)
                self.configObserver = nil
            }
            removeDeviceListenersLocked()
            micUsersTimer?.cancel()
            micUsersTimer = nil
            guard isRunning else { return }
            isRunning = false
            onBuffer = nil
            if let voiceInput {
                voiceInput.stop()
                self.voiceInput = nil
            } else {
                stopEngineLocked()
            }
        }
    }

    // MARK: - Speakers or headphones

    private static func fourCC(_ code: String) -> UInt32 {
        code.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Whether sound on this output can reach the mic. Speakers can; headphones and headsets can't.
    /// The built-in output covers both the MacBook speakers and the headphone jack, told apart by
    /// its data source. USB and Thunderbolt devices are usually headsets, so they count as headphones.
    public static func outputCanEcho(transportType: UInt32, dataSource: UInt32?) -> Bool {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            return dataSource != fourCC("hdpn")
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay:
            return true
        default:
            return false
        }
    }

    private static func currentOutputCanEcho() -> Bool {
        let device = defaultOutputDevice()
        guard device != kAudioObjectUnknown,
              let transport = uint32Property(device, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal)
        else { return false }
        let dataSource = uint32Property(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        return outputCanEcho(transportType: transport, dataSource: dataSource)
    }

    /// Voice processing runs only when speakers can echo into the mic and no other app is using it.
    private static func voiceProcessingSuitsCurrentState() -> Bool {
        currentOutputCanEcho() && !otherAppIsUsingMicrophone()
    }

    /// Whether any process other than Oatnote is capturing audio input, such as a call app.
    public static func otherAppIsUsingMicrophone() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        let ownPID = getpid()
        return processes.contains { process in
            guard uint32Property(process, kAudioProcessPropertyIsRunningInput, scope: kAudioObjectPropertyScopeGlobal) == 1
            else { return false }
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr else { return false }
            return pid != ownPID
        }
    }

    private static func defaultOutputDevice() -> AudioObjectID {
        uint32Property(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice,
            scope: kAudioObjectPropertyScopeGlobal
        ) ?? AudioObjectID(kAudioObjectUnknown)
    }

    private static func uint32Property(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    // MARK: - Voice processing

    private func startVoiceProcessingLocked() -> Bool {
        guard let onBuffer else { return false }
        let input = VoiceProcessingInput(onBuffer: onBuffer)
        do {
            try input.start()
            voiceInput = input
            logger.info("Microphone capture running with echo cancellation")
            return true
        } catch {
            logger.warning("Echo cancellation unavailable, recording the raw microphone: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static let defaultDeviceAddresses = [
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
    ]

    private static var dataSourceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func addDeviceListenersLocked() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.deviceQueue.async { self.scheduleReconcile() }
        }
        for var address in Self.defaultDeviceAddresses {
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, listener)
        }
        deviceListener = listener
        watchOutputDataSourceLocked()
    }

    private func removeDeviceListenersLocked() {
        guard let listener = deviceListener else { return }
        for var address in Self.defaultDeviceAddresses {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, listener)
        }
        unwatchOutputDataSourceLocked()
        deviceListener = nil
    }

    /// Plugging headphones into the jack keeps the same output device and changes its data source.
    private func watchOutputDataSourceLocked() {
        guard let listener = deviceListener else { return }
        let device = Self.defaultOutputDevice()
        guard device != watchedOutputDevice else { return }
        unwatchOutputDataSourceLocked()
        var address = Self.dataSourceAddress
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address),
              AudioObjectAddPropertyListenerBlock(device, &address, listenerQueue, listener) == noErr
        else { return }
        watchedOutputDevice = device
    }

    private func unwatchOutputDataSourceLocked() {
        guard let listener = deviceListener, watchedOutputDevice != kAudioObjectUnknown else { return }
        var address = Self.dataSourceAddress
        AudioObjectRemovePropertyListenerBlock(watchedOutputDevice, &address, listenerQueue, listener)
        watchedOutputDevice = AudioObjectID(kAudioObjectUnknown)
    }

    private func startMicUsersTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: deviceQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.checkMicUsers() }
        timer.resume()
        micUsersTimer = timer
    }

    /// Runs on `deviceQueue`. Steps aside at once when a call app opens the mic, and waits a few
    /// seconds after it closes before turning voice processing back on, since call apps often
    /// reopen the mic straight away.
    private func checkMicUsers() {
        let canEcho = Self.currentOutputCanEcho()
        lock.withLock { outputCanEcho = canEcho }
        let cancelling = isEchoCancelling
        if cancelling {
            idleChecks = 0
            guard Self.otherAppIsUsingMicrophone() else { return }
            logger.info("Another app is using the microphone, turning off echo cancellation so it hears the user normally")
            pendingReconcile?.cancel()
            reconcileWithCurrentDevices()
        } else if Self.voiceProcessingSuitsCurrentState() {
            idleChecks += 1
            guard idleChecks >= 3 else { return }
            pendingReconcile?.cancel()
            reconcileWithCurrentDevices()
            // If voice processing still is not running, it failed to start: try again in half a minute.
            idleChecks = isEchoCancelling ? 0 : -30
        } else {
            idleChecks = min(idleChecks, 0)
        }
    }

    /// Headsets usually change the input and output together, so wait for both before acting.
    /// Runs on `deviceQueue`.
    private func scheduleReconcile() {
        pendingReconcile?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reconcileWithCurrentDevices() }
        pendingReconcile = work
        deviceQueue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Switches between voice processing and the raw mic to suit the current output, and restarts
    /// voice processing on the new devices.
    private func reconcileWithCurrentDevices() {
        enum Outcome { case unchanged, restarted, failed }
        let outcome: Outcome = lock.withLock {
            guard isRunning else { return .unchanged }
            watchOutputDataSourceLocked()
            outputCanEcho = Self.currentOutputCanEcho()
            let wantsEchoCancellation = Self.voiceProcessingSuitsCurrentState()

            if let voiceInput {
                voiceInput.stop()
                self.voiceInput = nil
                if wantsEchoCancellation {
                    for attempt in 0..<5 {
                        if startVoiceProcessingLocked() { return .restarted }
                        logger.warning("Echo cancellation restart attempt \(attempt + 1, privacy: .public) failed")
                        Thread.sleep(forTimeInterval: 0.3)
                    }
                } else {
                    logger.info("Headphones on or another app is using the mic, recording the raw microphone")
                }
            } else {
                // The raw engine follows its own device changes; only switch if voice processing now suits.
                guard wantsEchoCancellation else { return .unchanged }
                stopEngineLocked()
                if startVoiceProcessingLocked() { return .restarted }
            }

            // Keep recording without echo cancellation rather than stop hearing the user.
            do {
                try startEngineLocked()
                return .restarted
            } catch {
                isRunning = false
                logger.error("Microphone capture could not restart: \(error.localizedDescription, privacy: .public)")
                return .failed
            }
        }
        if outcome == .restarted {
            logger.info("Microphone capture restarted after a device change")
            onDeviceChanged?()
        }
    }

    // MARK: - Raw microphone

    private func startEngineLocked() throws {
        guard let onBuffer else { return }
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicrophoneCaptureError.invalidInputFormat
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            guard buffer.frameLength > 0 else { return }
            onBuffer(buffer)
        }

        engine.prepare()
        try engine.start()
        logger.info("Microphone capture running at \(inputFormat.sampleRate, privacy: .public) Hz, \(inputFormat.channelCount, privacy: .public) ch")
    }

    private func stopEngineLocked() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
    }

    private func handleConfigurationChange() {
        // The new device may take a moment to settle (Bluetooth profile switches especially),
        // so retry a few times before giving up.
        let restarted: Bool = lock.withLock {
            guard isRunning, voiceInput == nil else { return false }
            stopEngineLocked()
            for attempt in 0..<5 {
                do {
                    try startEngineLocked()
                    return true
                } catch {
                    logger.warning("Microphone restart attempt \(attempt + 1, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    Thread.sleep(forTimeInterval: 0.3)
                }
            }
            return false
        }
        if restarted {
            onDeviceChanged?()
        } else {
            logger.error("Microphone capture could not restart after an input device change")
        }
    }

    deinit {
        stop()
    }
}
