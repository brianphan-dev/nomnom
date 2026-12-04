import AVFoundation
import Foundation
import Observation
import os
import Speech

// MARK: - Voice Dictation Controller

/// On-device-first speech recognition controller for hands-free meal description dictation.
/// Prefers on-device recognition when supported by the current locale, falls back cleanly
/// when unavailable, and surfaces calm, non-punitive error messages.
@MainActor
@Observable
public final class VoiceDictationController {
    public private(set) var isRecording: Bool = false
    public private(set) var transcript: String = ""
    public private(set) var errorMessage: String?
    public private(set) var audioLevel: Double = 0

    private let engine = SpeechCaptureEngine()
    private var activeSessionID: UUID?
    private var initialPrefix: String = ""
    private var transcriptCallback: (@MainActor (String) -> Void)?

    public init() {}

    deinit {
        engine.stop()
    }

    /// Requests Speech Recognition and Microphone permissions if needed, then streams live
    /// partial transcripts onto the main actor combined cleanly with `initialText`.
    public func start(
        initialText: String = "",
        onTranscriptUpdate: @escaping @MainActor (String) -> Void
    ) async {
        stop()

        errorMessage = nil
        initialPrefix = initialText
        transcript = initialText
        transcriptCallback = onTranscriptUpdate

        let speechStatus = await Self.requestSpeechAuthorization()
        switch speechStatus {
        case .authorized:
            break
        case .denied:
            errorMessage = "Speech recognition is turned off. Enable it in Settings to dictate meals."
            return
        case .restricted:
            errorMessage = "Speech recognition is unavailable on this device."
            return
        case .notDetermined:
            errorMessage = "Speech recognition permission was not completed."
            return
        @unknown default:
            errorMessage = "Speech recognition is unavailable right now."
            return
        }

        let micGranted = await Self.requestMicrophonePermission()
        guard micGranted else {
            errorMessage = "Microphone access is turned off. Enable it in Settings to dictate meals."
            return
        }

        let sessionID = UUID()
        activeSessionID = sessionID

        let startError = engine.start(
            onPartialTranscript: { [weak self] spoken, isFinal in
                Task { @MainActor [weak self] in
                    self?.handleTranscript(spoken: spoken, isFinal: isFinal, sessionID: sessionID)
                }
            },
            onAudioLevel: { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.handleAudioLevel(level, sessionID: sessionID)
                }
            },
            onError: { [weak self] failure in
                Task { @MainActor [weak self] in
                    self?.handleEngineError(failure, sessionID: sessionID)
                }
            }
        )

        if let startError {
            activeSessionID = nil
            isRecording = false
            audioLevel = 0
            errorMessage = startError.userMessage
            return
        }

        isRecording = true
    }

    /// Stops audio capture, removes the microphone tap, finishes recognition, and deactivates the audio session.
    public func stop() {
        activeSessionID = nil
        transcriptCallback = nil
        engine.stop()
        isRecording = false
        audioLevel = 0
    }

    // MARK: - MainActor Event Handling

    private func handleTranscript(spoken: String, isFinal: Bool, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }

        let combined = Self.combine(initialText: initialPrefix, spokenText: spoken)
        transcript = combined
        transcriptCallback?(combined)

        if isFinal {
            stop()
        }
    }

    private func handleAudioLevel(_ rawLevel: Double, sessionID: UUID) {
        guard activeSessionID == sessionID, isRecording else { return }
        let clamped = min(max(rawLevel, 0), 1)
        audioLevel = audioLevel * 0.65 + clamped * 0.35
    }

    private func handleEngineError(_ failure: SpeechEngineFailure, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        stop()

        if let message = failure.userMessage {
            errorMessage = message
        }
    }

    // MARK: - Permissions & Formatting

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    private static func combine(initialText: String, spokenText: String) -> String {
        let trimmedSpoken = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        if initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return trimmedSpoken
        }
        if trimmedSpoken.isEmpty {
            return initialText
        }
        if initialText.last?.isWhitespace == true {
            return initialText + trimmedSpoken
        }
        return "\(initialText) \(trimmedSpoken)"
    }
}

// MARK: - Speech Engine Failure

private enum SpeechEngineFailure: Sendable {
    case recognizerUnavailable
    case audioInputUnavailable
    case audioSessionFailed
    case noSpeechDetected
    case recognitionInterrupted

    var userMessage: String? {
        switch self {
        case .recognizerUnavailable:
            "Voice dictation is temporarily unavailable. You can type your meal instead."
        case .audioInputUnavailable:
            "Microphone input is unavailable right now. You can type your meal instead."
        case .audioSessionFailed:
            "Could not start voice dictation. You can type your meal instead."
        case .noSpeechDetected:
            "No speech detected. Tap the microphone to try again."
        case .recognitionInterrupted:
            "Voice dictation paused. You can continue typing or try again."
        }
    }
}

// MARK: - Thread-Safe Audio & Speech Capture Engine

private final class SpeechCaptureEngine: @unchecked Sendable {
    private struct ActiveState {
        var audioEngine: AVAudioEngine?
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
        var recognitionTask: SFSpeechRecognitionTask?
        var notificationObservers: [NSObjectProtocol] = []
        var hasInstalledTap: Bool = false
        var isStopping: Bool = false
        var lastLevelEmitTime: CFAbsoluteTime = 0
    }

    private let stateLock = OSAllocatedUnfairLock(uncheckedState: ActiveState())

    func start(
        onPartialTranscript: @escaping @Sendable (String, Bool) -> Void,
        onAudioLevel: @escaping @Sendable (Double) -> Void,
        onError: @escaping @Sendable (SpeechEngineFailure) -> Void
    ) -> SpeechEngineFailure? {
        stop()

        let recognizer = SFSpeechRecognizer(locale: Locale.current)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

        guard let recognizer, recognizer.isAvailable else {
            return .recognizerUnavailable
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            return .audioSessionFailed
        }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)

        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            return .audioInputUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        } else {
            request.requiresOnDeviceRecognition = false
        }

        let requestBox = UncheckedSendableBox(value: request)

        // Pass `format: nil` so AVAudioEngine binds to the hardware input format dynamically,
        // avoiding an Obj-C NSException when Bluetooth HFP / AirPods sample rates change.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            requestBox.value.append(buffer)

            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let shouldEmit = self.stateLock.withLockUnchecked { state -> Bool in
                guard !state.isStopping else { return false }
                if now - state.lastLevelEmitTime >= 0.04 {
                    state.lastLevelEmitTime = now
                    return true
                }
                return false
            }

            if shouldEmit {
                let normalizedLevel = Self.normalizedAudioLevel(from: buffer)
                onAudioLevel(normalizedLevel)
            }
        }

        let center = NotificationCenter.default
        let interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: nil
        ) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType),
                  type == .began
            else {
                return
            }
            self?.handleSystemInterruption(onError: onError)
        }

        let routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: audioSession,
            queue: nil
        ) { [weak self] notification in
            guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
            else {
                return
            }
            switch reason {
            case .oldDeviceUnavailable, .newDeviceAvailable, .noSuitableRouteForCategory:
                self?.handleSystemInterruption(onError: onError)
            default:
                break
            }
        }

        let configChangeObserver = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemInterruption(onError: onError)
        }

        // Clear `isStopping` and publish active engine/observers BEFORE starting audio or
        // recognition so early audio levels, errors, or interruptions are never dropped.
        stateLock.withLockUnchecked { state in
            state.audioEngine = audioEngine
            state.recognitionRequest = request
            state.recognitionTask = nil
            state.notificationObservers = [interruptionObserver, routeChangeObserver, configChangeObserver]
            state.hasInstalledTap = true
            state.isStopping = false
            state.lastLevelEmitTime = 0
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stop()
            return .audioSessionFailed
        }

        let recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let isStopping = self?.stateLock.withLockUnchecked { $0.isStopping } ?? true
            guard !isStopping else { return }

            if let result {
                let spoken = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                onPartialTranscript(spoken, isFinal)
                if isFinal {
                    return
                }
            }

            if let error {
                let nsError = error as NSError
                // Ignore cancellation codes (e.g. 203 / 216) when shutting down.
                if nsError.code == 203 || nsError.code == 216 {
                    return
                }
                if nsError.code == 1110 {
                    onError(.noSpeechDetected)
                } else {
                    onError(.recognitionInterrupted)
                }
            }
        }

        let stoppedDuringStartup = stateLock.withLockUnchecked { state -> Bool in
            if state.isStopping {
                return true
            }
            state.recognitionTask = recognitionTask
            return false
        }

        if stoppedDuringStartup {
            recognitionTask.cancel()
        }

        return nil
    }

    func stop() {
        let snapshot = stateLock.withLockUnchecked { state -> (
            AVAudioEngine?,
            SFSpeechAudioBufferRecognitionRequest?,
            SFSpeechRecognitionTask?,
            [NSObjectProtocol],
            Bool
        ) in
            state.isStopping = true
            let current = (
                state.audioEngine,
                state.recognitionRequest,
                state.recognitionTask,
                state.notificationObservers,
                state.hasInstalledTap
            )
            state.audioEngine = nil
            state.recognitionRequest = nil
            state.recognitionTask = nil
            state.notificationObservers.removeAll()
            state.hasInstalledTap = false
            return current
        }

        let (audioEngine, request, task, observers, hasTap) = snapshot

        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }

        if let audioEngine {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            if hasTap {
                audioEngine.inputNode.removeTap(onBus: 0)
            }
        }

        request?.endAudio()
        task?.cancel()

        if audioEngine != nil || request != nil || task != nil {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func handleSystemInterruption(onError: @escaping @Sendable (SpeechEngineFailure) -> Void) {
        let shouldHandle = stateLock.withLockUnchecked { !$0.isStopping }
        guard shouldHandle else { return }
        stop()
        onError(.recognitionInterrupted)
    }

    private static func normalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }

        let rms: Double
        if let channelData = buffer.floatChannelData {
            let samples = channelData[0]
            var sumSquares: Double = 0
            for index in 0..<frameCount {
                let sample = Double(samples[index])
                sumSquares += sample * sample
            }
            rms = sqrt(sumSquares / Double(frameCount))
        } else if let int16Data = buffer.int16ChannelData {
            let samples = int16Data[0]
            let scale = 1.0 / Double(Int16.max)
            var sumSquares: Double = 0
            for index in 0..<frameCount {
                let sample = Double(samples[index]) * scale
                sumSquares += sample * sample
            }
            rms = sqrt(sumSquares / Double(frameCount))
        } else {
            return 0
        }

        let decibels = 20.0 * log10(max(rms, 1e-6))
        // Map typical spoken voice range (-55 dB to -12 dB) onto 0...1.
        return min(max((decibels + 55.0) / 43.0, 0), 1)
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}
