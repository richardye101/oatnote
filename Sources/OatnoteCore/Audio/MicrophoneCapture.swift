import AVFoundation
import Foundation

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
public final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var isRunning = false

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
            isRunning = true
        }
    }

    public func stop() {
        lock.withLock {
            guard isRunning else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            isRunning = false
        }
    }

    deinit {
        stop()
    }
}
