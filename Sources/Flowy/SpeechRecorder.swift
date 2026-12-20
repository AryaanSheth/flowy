import AVFoundation
import Speech

@MainActor
final class SpeechRecorder {
    private var capture: AudioCapture?
    private var recognizer: SFSpeechRecognizer?
    private var generation = 0
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var completion: ((Result<String, Error>) -> Void)?
    private var bestText = ""
    private var stopping = false
    private var finalTimeout: DispatchWorkItem?
    private var vadCallback: (() -> Void)?
    private var vadSilenceTimeout: TimeInterval = 0.6
    private var vadWorkItem: DispatchWorkItem?
    private var partial: ((String) -> Void)?

    func warmUpRecognizer(localeIdentifier: String? = nil) {
        guard completion == nil else { return }
        recognizer = Self.makeRecognizer(localeIdentifier: localeIdentifier)
        guard recognizer?.isAvailable == true,
              recognizer?.supportsOnDeviceRecognition == true,
              SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = false
        req.taskHint = .dictation
        req.requiresOnDeviceRecognition = true
        let task = recognizer?.recognitionTask(with: req) { _, _ in }
        req.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { task?.cancel() }
    }

    func start(
        deviceUID: String?,
        localeIdentifier: String?,
        contextualStrings: [String] = [],
        onPartial: ((String) -> Void)? = nil,
        onLevel: ((Double) -> Void)? = nil,
        onVADStop: (() -> Void)? = nil,
        vadSilenceSeconds: TimeInterval = 0.6,
        completion: @escaping (Result<String, Error>) -> Void
    ) throws {
        guard self.completion == nil else { throw FlowyError.message("Recording already active") }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw FlowyError.message("Speech Recognition is not authorized")
        }
        guard let recognizer = Self.makeRecognizer(localeIdentifier: localeIdentifier),
              recognizer.supportsOnDeviceRecognition else {
            let localeName = localeIdentifier ?? Locale.current.identifier
            throw FlowyError.message("On-device speech recognition is unavailable for \(localeName). Choose another language or use local Whisper.")
        }
        guard recognizer.isAvailable else {
            throw FlowyError.message("macOS Speech Recognition is unavailable. Enable Siri and Dictation in System Settings, then try again.")
        }
        let input = try AudioCapture(deviceUID: deviceUID)
        let id = begin(completion: completion)
        self.recognizer = recognizer
        capture = input
        partial = onPartial
        vadCallback = onVADStop
        vadSilenceTimeout = vadSilenceSeconds
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if !contextualStrings.isEmpty { request.contextualStrings = contextualStrings }
        request.requiresOnDeviceRecognition = true
        recognitionRequest = request
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal == true
            DispatchQueue.main.async {
                self?.receive(text, final: final, generation: id, error: error)
            }
        }
        do {
            try input.start(onLevel: onLevel, interrupted: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == id, !self.stopping else { return }
                    self.finish(.failure(FlowyError.message("Microphone configuration changed")))
                }
            }, append: { request.append($0) })
        } catch {
            cancel()
            throw error
        }
    }

    func begin(completion: @escaping (Result<String, Error>) -> Void) -> Int {
        cancel()
        generation &+= 1
        self.completion = completion
        stopping = false
        return generation
    }

    func receive(_ text: String, final: Bool, generation id: Int, error: Error? = nil) {
        guard generation == id, completion != nil else { return }
        if final {
            finish(.success(text))
            return
        }
        let changed = text != bestText && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if changed { bestText = text }
        if let error {
            finish(stopping && !bestText.isEmpty ? .success(bestText) : .failure(error))
        } else if changed && !stopping {
            partial?(text)
            guard let callback = vadCallback else { return }
            vadWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.generation == id, self.completion != nil, !self.stopping else { return }
                self.vadCallback = nil
                callback()
            }
            vadWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + vadSilenceTimeout, execute: item)
        }
    }

    func stop() {
        guard completion != nil, !stopping else { return }
        stopping = true
        vadWorkItem?.cancel()
        capture?.stop()
        recognitionRequest?.endAudio()
        let id = generation
        let timeout = DispatchWorkItem { [weak self] in self?.expire(generation: id) }
        finalTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500), execute: timeout)
    }

    func expire(generation id: Int) {
        guard generation == id, completion != nil, stopping else { return }
        finish(.success(bestText))
    }

    private func finish(_ result: Result<String, Error>) {
        guard let callback = completion else { return }
        cancel()
        callback(result)
    }

    func cancel() {
        completion = nil
        partial = nil
        bestText = ""
        vadCallback = nil
        vadWorkItem?.cancel()
        vadWorkItem = nil
        finalTimeout?.cancel()
        finalTimeout = nil
        capture?.stop()
        capture = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
    }

    private static func makeRecognizer(localeIdentifier: String?) -> SFSpeechRecognizer? {
        guard let localeIdentifier, !localeIdentifier.isEmpty else {
            return SFSpeechRecognizer(locale: Locale.current)
        }
        return SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
    }

    nonisolated static func shouldEmitLevel(
        now: TimeInterval,
        lastSentAt: inout TimeInterval,
        minInterval: TimeInterval = 1.0 / 15.0
    ) -> Bool {
        guard lastSentAt == 0 || now - lastSentAt >= minInterval else { return false }
        lastSentAt = now
        return true
    }

    nonisolated static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let channelCount = max(1, Int(buffer.format.channelCount))
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for channel in 0..<channelCount {
            let samples = channelData[channel]
            for frame in 0..<frameLength {
                let sample = samples[frame]
                sum += sample * sample
            }
        }
        let rms = sqrt(sum / Float(frameLength * channelCount))
        guard rms.isFinite, rms > 0 else { return 0 }
        let normalized = min(1, max(0, (Double(20 * log10(rms)) + 45) / 33))
        return pow(normalized, 0.72)
    }
}
