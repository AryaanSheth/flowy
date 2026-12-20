import AudioToolbox
import AVFoundation
import Speech

final class SpeechRecorder {
    private let engine = AVAudioEngine()
    private var recognizer = SFSpeechRecognizer(locale: Locale.current)

    // Incremented on every start() — stale callbacks bail out on mismatch.
    private var generation = 0

    // Per-recording state
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var completion: ((Result<String, Error>) -> Void)?
    private var bestText = ""
    private var finished = false
    private var stopping = false
    private var tapInstalled = false
    private var finalTimeout: DispatchWorkItem?
    private var lastLevelSentAt: TimeInterval = 0

    // VAD: fires when the recognizer produces no new text for vadSilenceTimeout seconds.
    // This is transcription-stability based — the speech engine already knows when
    // speech has stopped, so no microphone level calibration is needed.
    private var vadCallback: (() -> Void)?
    private var vadSilenceTimeout: TimeInterval = 0.6
    private var vadWorkItem: DispatchWorkItem?
    private var vadFired = false

    // MARK: – Warm-up

    func warmUpRecognizer(localeIdentifier: String? = nil) {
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
        FlowyLog.info("SpeechRecorder recognizer warm-up started")
    }

    // MARK: – Recording

    func start(
        deviceUID: String?,
        localeIdentifier: String?,
        maxSeconds: Int,
        contextualStrings: [String] = [],
        onPartial: ((String) -> Void)? = nil,
        onLevel: ((Double) -> Void)? = nil,
        onVADStop: (() -> Void)? = nil,
        vadSilenceSeconds: TimeInterval = 0.6,
        vadSpeechThresholdDB: Float = -25.0,
        completion: @escaping (Result<String, Error>) -> Void
    ) throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw FlowyError.message("Speech Recognition is not authorized")
        }
        recognizer = Self.makeRecognizer(localeIdentifier: localeIdentifier)
        guard recognizer != nil else {
            let localeName = localeIdentifier ?? Locale.current.identifier
            throw FlowyError.message("Speech Recognition is unavailable for \(localeName). Choose another language or use local Whisper.")
        }
        guard recognizer?.isAvailable == true else {
            throw FlowyError.message("macOS Speech Recognition is unavailable. Enable Siri and Dictation in System Settings, then try again.")
        }
        guard recognizer?.supportsOnDeviceRecognition == true else {
            let localeName = localeIdentifier ?? Locale.current.identifier
            throw FlowyError.message("On-device speech recognition is unavailable for \(localeName). Choose another language or use local Whisper.")
        }

        try configureInputDevice(uid: deviceUID)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw FlowyError.message("No microphone input format is available")
        }

        generation &+= 1
        let myGeneration = generation

        self.completion = completion
        bestText = ""
        finished = false
        stopping = false
        finalTimeout = nil
        lastLevelSentAt = 0
        vadCallback = onVADStop
        vadSilenceTimeout = vadSilenceSeconds
        vadWorkItem?.cancel()
        vadWorkItem = nil
        vadFired = false

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // Bias recognition toward the user's custom vocabulary so names/jargon
        // are heard correctly up front, not just patched afterwards.
        if !contextualStrings.isEmpty {
            request.contextualStrings = contextualStrings
        }
        request.requiresOnDeviceRecognition = true
        recognitionRequest = request

        recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            guard let self, self.generation == myGeneration else { return }

            if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                let changed = text != self.bestText
                self.bestText = text

                if changed {
                    onPartial?(text)
                }

                // Reschedule VAD timer every time new text arrives.
                // When text stops changing (user stopped talking), the timer fires.
                if changed, let cb = self.vadCallback, !self.stopping, !self.vadFired {
                    self.scheduleVAD(cb: cb, generation: myGeneration)
                }
            }

            if result?.isFinal == true {
                self.finish(.success(self.bestText))
                return
            }

            if let error {
                if self.stopping, !self.bestText.isEmpty {
                    self.finish(.success(self.bestText))
                } else {
                    self.finish(.failure(Self.normalizedSpeechError(error)))
                }
            }
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak request] buffer, _ in
            request?.append(buffer)
            if let self, let onLevel,
               Self.shouldEmitLevel(
                   now: ProcessInfo.processInfo.systemUptime,
                   lastSentAt: &self.lastLevelSentAt
               ) {
                onLevel(Self.normalizedLevel(from: buffer))
            }
        }
        tapInstalled = true

        do {
            try engine.start()
        } catch {
            generation &+= 1
            vadWorkItem?.cancel()
            vadWorkItem = nil
            finalTimeout?.cancel()
            finalTimeout = nil
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            engine.stop()
            recognitionTask?.cancel()
            recognitionTask = nil
            recognitionRequest = nil
            self.completion = nil
            bestText = ""
            finished = false
            stopping = false
            vadCallback = nil
            vadFired = false
            throw error
        }
    }

    func stop() {
        guard !stopping else { return }
        stopping = true
        vadWorkItem?.cancel()
        vadWorkItem = nil

        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()

        // Tell the recognizer no more audio is coming, then wait for it to flush
        // the last buffered audio into a final result. The streaming recognizer
        // lags realtime by ~1s, so finishing immediately here drops the trailing
        // words the user just spoke. The timeout is a safety net if isFinal never
        // arrives — on-device flush of ~1s of audio is much faster than realtime.
        recognitionRequest?.endAudio()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(.success(self.bestText))
        }
        finalTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500), execute: timeout)
    }

    // MARK: – Transcription-stability VAD

    private func scheduleVAD(cb: @escaping () -> Void, generation: Int) {
        vadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation,
                  !self.stopping, !self.vadFired else { return }
            self.vadFired = true
            FlowyLog.info("VAD: silence detected after transcription stabilised")
            cb()
        }
        vadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + vadSilenceTimeout, execute: item)
    }

    // MARK: – Finish

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true

        vadWorkItem?.cancel()
        vadWorkItem = nil
        finalTimeout?.cancel()
        finalTimeout = nil

        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil

        completion?(result)
        completion = nil
    }

    // MARK: – Device configuration

    private func configureInputDevice(uid: String?) throws {
        guard let uid, !uid.isEmpty else { return }
        guard var deviceID = AudioDeviceManager.audioDeviceID(forUID: uid) else {
            throw FlowyError.message("Selected input device was not found")
        }
        guard let audioUnit = engine.inputNode.audioUnit else {
            throw FlowyError.message("No microphone audio unit is available")
        }

        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw FlowyError.message("Could not switch to the selected microphone")
        }
    }

    private static func makeRecognizer(localeIdentifier: String?) -> SFSpeechRecognizer? {
        guard let localeIdentifier, !localeIdentifier.isEmpty else {
            return SFSpeechRecognizer(locale: Locale.current)
        }
        return SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
    }

    private static func normalizedSpeechError(_ error: Error) -> Error {
        let msg = error.localizedDescription.lowercased()
        if msg.contains("siri") || msg.contains("dictation") {
            return FlowyError.message("macOS says Siri and Dictation are disabled. Enable Dictation in System Settings > Keyboard > Dictation, then try again.")
        }
        return error
    }

    static func shouldEmitLevel(
        now: TimeInterval,
        lastSentAt: inout TimeInterval,
        minInterval: TimeInterval = 1.0 / 15.0
    ) -> Bool {
        guard lastSentAt == 0 || now - lastSentAt >= minInterval else {
            return false
        }
        lastSentAt = now
        return true
    }

    static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Double {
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

        let meanSquare = sum / Float(frameLength * channelCount)
        let rms = sqrt(meanSquare)
        guard rms.isFinite, rms > 0 else { return 0 }

        let db = 20 * log10(rms)
        // Map quiet speech around -45 dB to low movement and strong speech around
        // -12 dB to full movement, with a slight curve so normal speech feels lively.
        let normalized = min(1, max(0, (Double(db) + 45) / 33))
        return pow(normalized, 0.72)
    }
}
