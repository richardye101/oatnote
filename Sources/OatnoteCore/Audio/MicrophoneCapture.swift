import AVFoundation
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

/// Captures microphone audio via `AVAudioEngine` and forwards PCM buffers to a callback.
///
/// When the input device changes mid-recording (a Bluetooth headset connects, disconnects, or switches
/// into call mode), `AVAudioEngine` stops itself and posts `AVAudioEngineConfigurationChange`.
/// The capture listens for that and restarts on the new default input so recording keeps going.
public final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var isRunning = false
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var configObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "com.oatnote.app", category: "MicrophoneCapture")

    /// Called after the capture restarts on a different input device.
    public var onDeviceChanged: (@Sendable () -> Void)?

    public init() {}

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
            try startEngineLocked()
            isRunning = true

            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self] _ in
                self?.handleConfigurationChange()
            }
        }
    }

    public func stop() {
        lock.withLock {
            if let configObserver {
                NotificationCenter.default.removeObserver(configObserver)
                self.configObserver = nil
            }
            guard isRunning else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            isRunning = false
            onBuffer = nil
        }
    }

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

    private func handleConfigurationChange() {
        // The new device may take a moment to settle (Bluetooth profile switches especially),
        // so retry a few times before giving up.
        let restarted: Bool = lock.withLock {
            guard isRunning else { return false }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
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
