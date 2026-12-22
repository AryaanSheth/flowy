import AVFoundation
import Speech

private final class SpeechInput {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func route(to next: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        request = next
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        request?.append(buffer)
    }
}

@MainActor
final class SpeechRecorder {
    struct Interrupted: LocalizedError {
        let text: String
        let reason: String
        var errorDescription: String? { reason }
    }

    private var capture: AudioCapture?
    private var recognizer: SFSpeechRecognizer?
    private var generation = 0
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var completion: ((Result<String, Error>) -> Void)?
    private var bestText = ""
    private var stopping = false
    private var finalTimeout: DispatchWorkItem?
    private let inputRoute = SpeechInput()
    private var renew: ((Int) -> Void)?
    private var completed = ""
    private var previousWindow = ""
    private var windowTimes: Range<TimeInterval>?
    private var consecutiveErrors = 0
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
        let id = begin(renew: { [weak self] id in
            self?.startRequest(recognizer, contextualStrings: contextualStrings, id: id)
        }, completion: completion)
        self.recognizer = recognizer
        capture = input
        partial = onPartial
        let request = prepareRequest(contextualStrings)
        do {
            try input.start(onLevel: onLevel, interrupted: { [weak self, weak input] in
                DispatchQueue.main.async {
                    guard let self, let input, self.capture === input, !self.stopping else { return }
                    self.finish(.failure(FlowyError.message("Microphone configuration changed")))
                }
            }, append: inputRoute.append)
            recognize(request, using: recognizer, id: id)
        } catch {
            cancel()
            throw error
        }
    }

    private func startRequest(_ recognizer: SFSpeechRecognizer, contextualStrings: [String], id: Int) {
        recognize(prepareRequest(contextualStrings), using: recognizer, id: id)
    }

    private func prepareRequest(_ contextualStrings: [String]) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if !contextualStrings.isEmpty { request.contextualStrings = contextualStrings }
        request.requiresOnDeviceRecognition = true
        inputRoute.route(to: request)
        recognitionTask?.cancel()
        recognitionRequest = request
        return request
    }

    private func recognize(_ request: SFSpeechAudioBufferRecognitionRequest, using recognizer: SFSpeechRecognizer, id: Int) {
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcription = result?.bestTranscription
            let text = transcription?.formattedString ?? ""
            let times: Range<TimeInterval>?
            if let first = transcription?.segments.first, let last = transcription?.segments.last,
               first.timestamp >= 0, last.timestamp + last.duration > first.timestamp {
                times = first.timestamp..<(last.timestamp + last.duration)
            } else {
                times = nil
            }
            let final = result?.isFinal == true
            DispatchQueue.main.async {
                self?.receive(text, final: final, generation: id, error: error, times: times)
            }
        }
    }

    func begin(renew: ((Int) -> Void)? = nil, completion: @escaping (Result<String, Error>) -> Void) -> Int {
        cancel()
        generation &+= 1
        self.completion = completion
        self.renew = renew
        stopping = false
        return generation
    }

    func receive(_ text: String, final: Bool, generation id: Int, error: Error? = nil,
                 times: Range<TimeInterval>? = nil) {
        guard generation == id, completion != nil else { return }
        let usable = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let newAudio = times.flatMap { next in
            windowTimes.map { prior in next.lowerBound >= prior.upperBound && next.lowerBound > prior.lowerBound + 0.25 }
        } ?? false
        let changed = usable && (newAudio || !text.utf16.elementsEqual(bestText.utf16))
        if changed {
            if newAudio {
                completed = transcript
                previousWindow = ""
            } else if (bestText.count > 96 && text.count + 48 < bestText.count) ||
                        ((times == nil || windowTimes == nil) && Self.lostOpening(bestText, text)) {
                previousWindow = currentWindow
            }
            if !previousWindow.isEmpty && text.lowercased().hasPrefix(previousWindow.lowercased()) { previousWindow = "" }
            bestText = text
            consecutiveErrors = 0
        }
        if usable { windowTimes = times }
        if (final || error != nil), !stopping, let renew {
            if let error, !final, !usable, bestText.isEmpty,
               !((error as NSError).domain == "kAFAssistantErrorDomain" && (error as NSError).code == 1110) {
                consecutiveErrors += 1
                if consecutiveErrors > 2 {
                    finish(.failure(error))
                    return
                }
            }
            completed = transcript
            previousWindow = ""
            bestText = ""
            windowTimes = nil
            generation &+= 1
            renew(generation)
            if !completed.isEmpty { partial?(completed) }
        } else if final {
            let emptyFinal = !usable && renew == nil && completed.isEmpty && previousWindow.isEmpty && bestText.count <= 96
            finish(.success(emptyFinal ? "" : transcript))
        } else if let error {
            finish(stopping && !transcript.isEmpty ? .success(transcript) : .failure(error))
        } else if changed && !stopping {
            partial?(transcript)
        }
    }

    private var transcript: String {
        Self.join(completed, currentWindow)
    }

    private static func lostOpening(_ old: String, _ next: String) -> Bool {
        guard old.utf8.count >= 20, next.utf8.count * 2 < old.utf8.count else { return false }
        let words = old.split(whereSeparator: \.isWhitespace)
        guard words.count >= 5 else { return false }
        let prefix = words.prefix(2).joined(separator: " ").lowercased()
        return !next.lowercased().hasPrefix(prefix)
    }

    private var currentWindow: String {
        if previousWindow.isEmpty || bestText.isEmpty {
            return previousWindow + bestText
        } else if previousWindow.lowercased().hasSuffix(bestText.lowercased()) ||
                    previousWindow.lowercased().hasPrefix(bestText.lowercased()) {
            return previousWindow
        } else if let overlap = Self.overlappingTail(previousWindow, bestText) {
            return overlap
        } else if let tail = StreamingContinuationPlanner.continuationText(
            committed: previousWindow, resetTarget: bestText, maxLiveRollbackCharacters: 48
        ) {
            return previousWindow + tail
        }
        return Self.join(previousWindow, bestText)
    }

    private static func overlappingTail(_ earlier: String, _ later: String) -> String? {
        let left = earlier.split(whereSeparator: \.isWhitespace)
        let right = later.split(whereSeparator: \.isWhitespace)
        let count = min(left.count, right.count, 48)
        guard count >= 2 else { return nil }
        func key(_ value: Substring) -> String {
            value.trimmingCharacters(in: .punctuationCharacters).lowercased()
        }
        let suffix = left.suffix(count).map(key)
        let prefix = right.prefix(count).map(key)
        for length in stride(from: count, through: 2, by: -1) {
            if suffix.suffix(length).elementsEqual(prefix.prefix(length)) {
                return String(earlier[..<left[left.count - length].startIndex]) + later
            }
        }
        return nil
    }

    private static func join(_ first: String, _ second: String) -> String {
        guard !first.isEmpty, !second.isEmpty else { return first + second }
        let space = first.last?.isWhitespace != true && second.first?.isWhitespace != true &&
            second.first?.isPunctuation != true
        return first + (space ? " " : "") + second
    }

    func stop() {
        guard completion != nil, !stopping else { return }
        stopping = true
        capture?.stop()
        recognitionRequest?.endAudio()
        let id = generation
        let timeout = DispatchWorkItem { [weak self] in self?.expire(generation: id) }
        finalTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500), execute: timeout)
    }

    func expire(generation id: Int) {
        guard generation == id, completion != nil, stopping else { return }
        finish(.success(transcript))
    }

    private func finish(_ result: Result<String, Error>) {
        guard let callback = completion else { return }
        let recovered = result.mapError { error -> Error in
            guard !transcript.isEmpty else { return error }
            return Interrupted(text: transcript, reason: error.localizedDescription)
        }
        cancel()
        callback(recovered)
    }

    func cancel() {
        completion = nil
        partial = nil
        bestText = ""
        previousWindow = ""
        windowTimes = nil
        completed = ""
        consecutiveErrors = 0
        renew = nil
        finalTimeout?.cancel()
        finalTimeout = nil
        capture?.stop()
        capture = nil
        inputRoute.route(to: nil)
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
