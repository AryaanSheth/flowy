import AppKit
import AVFoundation
import ServiceManagement
import Speech

extension PermissionState {
    func recordingBlock(for backend: RecognitionBackend) -> String? {
        guard microphoneAuthorized else { return "Microphone access is not authorized." }
        if backend == .apple && !speechAuthorized { return "Speech Recognition is not authorized." }
        return nil
    }
}

final class RecordingSession {
    enum Destination { case dictation, practice }
    enum Outcome: Equatable {
        case discarded
        case preview(String)
        case dictation(String)
        case failure(String)
    }

    let destination: Destination
    let backend: RecognitionBackend
    private var discarded = false

    init(destination: Destination, backend: RecognitionBackend) {
        self.destination = destination
        self.backend = backend
    }

    func discardPractice() {
        if destination == .practice { discarded = true }
    }

    func finish(_ result: Result<String, Error>, active: inout RecordingSession?) -> Outcome? {
        guard active === self else { return nil }
        active = nil
        guard !discarded else { return .discarded }
        switch result {
        case .failure(let error):
            let message = error.localizedDescription
            let lower = message.lowercased()
            if lower.contains("siri") || lower.contains("dictation") {
                return .failure("macOS says Siri and Dictation are disabled. Enable Dictation in System Settings > Keyboard > Dictation, then try again.")
            }
            return .failure(message)
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure("No speech was recognized. Check that Dictation is enabled and the selected microphone is receiving audio.")
            }
            switch destination {
            case .practice: return .preview(trimmed)
            case .dictation: return .dictation(trimmed)
            }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var status: AppStatus = .idle
    @Published private(set) var practiceTranscript: String?
    @Published private(set) var config: AppConfig
    @Published private(set) var history: [String] = [] {
        didSet { UserDefaults.standard.set(history, forKey: Self.historyKey) }
    }
    private static let historyKey = "history.entries"
    @Published private(set) var permissions = PermissionState()
    @Published private(set) var stats: DictationStats {
        didSet {
            stats.save()
            onStatsChanged?(stats)
        }
    }
    @Published private(set) var liveWordCount: Int = 0
    @Published private(set) var liveWPM: Int = 0
    @Published private(set) var liveDurationSeconds: Double = 0
    @Published var lastError: String? {
        didSet { onLastErrorChanged?(lastError) }
    }

    var onStatusChanged: ((AppStatus) -> Void)?
    var onRecordingHUD: ((RecordingHUD) -> Void)?
    var onHotkeyChanged: ((String) -> Void)?
    var onAudioLevelChanged: ((Double) -> Void)?
    var onLastErrorChanged: ((String?) -> Void)?
    var onStatsChanged: ((DictationStats) -> Void)?
    var onConfigChanged: ((AppConfig) -> Void)?
    /// Set by AppDelegate on macOS 14+ to provide Apple Translation support.
    var translateText: ((String, String) async throws -> String)?

    private let speechRecorder = SpeechRecorder()
    private let whisperRecorder = WhisperRecorder()
    private var activeSession: RecordingSession?
    private var output: TextOutput?
    private var capturedBundleID: String?
    private var recordingTimeout: DispatchWorkItem?
    private var statsTick: DispatchWorkItem?
    private var recordingStartedAt: Date?
    private var recordingStoppedAt: Date?
    private var latestPartialText = ""
    private var streamingEnabledForRecording = false
    private var ollamaWarmUpTask: Task<Void, Never>?

    init(config: AppConfig = .load()) {
        self.config = config
        self.stats = .load()
        let saved = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []
        self.history = Array(saved.prefix(config.historySize))
        refreshPermissions()
    }

    var configPath: String {
        AppConfig.configURL.path
    }

    func requestInitialPermissions() {
        refreshPermissions()
        if config.recognitionBackend == .apple, SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                DispatchQueue.main.async { self?.refreshPermissions() }
            }
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async {
                self?.refreshPermissions()
                if granted {
                    FlowyLog.info("Microphone access authorized")
                }
            }
        }
    }

    func warmUpAuthorizedRecognition() {
        refreshPermissions()
        guard status == .idle, permissions.microphoneAuthorized else { return }
        switch config.recognitionBackend {
        case .apple:
            guard permissions.speechAuthorized else { return }
            speechRecorder.warmUpRecognizer(localeIdentifier: config.recognitionLocaleIdentifier)
        case .whisper:
            whisperRecorder.warmUp(model: config.whisperModel)
        }
    }

    func refreshPermissions() {
        permissions = PermissionState(
            speechAuthorized: SFSpeechRecognizer.authorizationStatus() == .authorized,
            microphoneAuthorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            accessibilityTrusted: AXIsProcessTrusted()
        )
    }

    func saveConfig(_ nextConfig: AppConfig) throws {
        let oldConfig = config
        let clean = nextConfig.sanitized()
        try clean.save()
        config = clean
        if streamingEnabledForRecording && !shouldStreamPartials {
            streamingEnabledForRecording = false
            output?.invalidate()
        }
        if effectiveOutputMode == .clipboard || isDisabled {
            output?.invalidate()
        }
        onConfigChanged?(clean)

        if oldConfig.hotkey != clean.hotkey || oldConfig.hotkeyMode != clean.hotkeyMode {
            onHotkeyChanged?(clean.hotkey)
        }

        if clean.recognitionBackend == .apple,
           oldConfig.recognitionBackend != .apple || oldConfig.recognitionLocaleIdentifier != clean.recognitionLocaleIdentifier {
            warmUpAuthorizedRecognition()
        }

        // Preload (and on first use, download) the Whisper model when the user
        // switches to it or picks a different model, so the first recording isn't slow.
        if clean.recognitionBackend == .whisper,
           oldConfig.recognitionBackend != .whisper || oldConfig.whisperModel != clean.whisperModel {
            whisperRecorder.warmUp(model: clean.whisperModel)
        }

        if oldConfig.autostart != clean.autostart {
            applyAutostart(enabled: clean.autostart)
        }
    }

    func startRecording() {
        startRecording(destination: .dictation)
    }

    func startPracticeRecording() {
        startRecording(destination: .practice)
    }

    func discardPracticeRecording() {
        practiceTranscript = nil
        guard let session = activeSession, session.destination == .practice else { return }
        cancelRecording()
    }

    func cancelRecording() {
        guard status != .idle else { return }
        if let session = activeSession {
            session.discardPractice()
            activeSession = nil
            switch session.backend {
            case .apple: speechRecorder.cancel()
            case .whisper: whisperRecorder.cancel()
            }
        }
        output?.invalidate()
        onRecordingHUD?(.cancelled(checkField: output != nil))
        resetRecording()
    }

    private func startRecording(destination: RecordingSession.Destination) {
        guard status == .idle, activeSession == nil else { return }

        if destination == .practice { practiceTranscript = nil }
        lastError = nil
        onRecordingHUD?(.starting)
        FlowyLog.info("Recording start requested")
        refreshPermissions()
        if let reason = permissions.recordingBlock(for: config.recognitionBackend) {
            lastError = reason
            onRecordingHUD?(.blocked(reason))
            FlowyLog.warn("Recording blocked: \(reason)")
            if destination == .dictation { requestInitialPermissions() }
            return
        }

        if destination == .dictation, !prepareDictation() {
            onRecordingHUD?(.blocked("Check the Flowy menu for details."))
            return
        }
        let session = RecordingSession(destination: destination, backend: config.recognitionBackend)
        activeSession = session
        beginCapture(session)
    }

    private func prepareDictation() -> Bool {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        if let bundleID = frontmostApp?.bundleIdentifier,
           config.disabledAppBundleIDs.contains(bundleID) {
            lastError = "Flowy is disabled in \(frontmostApp?.localizedName ?? bundleID)."
            FlowyLog.warn("Recording blocked: disabled app bundleID=\(bundleID)")
            return false
        }

        capturedBundleID = frontmostApp?.bundleIdentifier
        do {
            output = try TextOutput(field: FocusedField.capture(
                app: frontmostApp, avoidSecure: config.avoidSecureTextFields, insert: effectiveOutputMode != .clipboard
            ))
        } catch {
            capturedBundleID = nil
            lastError = error.localizedDescription
            return false
        }

        recordingStartedAt = Date()
        recordingStoppedAt = nil
        latestPartialText = ""
        liveWordCount = 0
        liveWPM = 0
        liveDurationSeconds = 0
        streamingEnabledForRecording = shouldStreamPartials
        warmUpLocalPolishIfNeeded(config)
        return true
    }

    private func beginCapture(_ session: RecordingSession) {
        do {
            let onLevel: (Double) -> Void = { [weak self] level in
                DispatchQueue.main.async {
                    guard self?.activeSession === session, self?.status == .recording else { return }
                    self?.onAudioLevelChanged?(level)
                }
            }
            let completion: (Result<String, Error>) -> Void = { [weak self] result in
                Task { @MainActor in await self?.handleRecognition(result, session: session) }
            }
            if session.backend == .whisper {
                FlowyLog.info("Recording started (whisper) model=\(config.whisperModel) inputDevice=\(config.inputDevice ?? "default")")
                try whisperRecorder.start(
                    deviceUID: config.inputDevice,
                    model: config.whisperModel,
                    onLevel: onLevel,
                    completion: completion
                )
            } else {
                FlowyLog.info("Recording started inputDevice=\(config.inputDevice ?? "default")")
                let vadStop: (() -> Void)? = config.vadEnabled ? { [weak self] in
                    Task { @MainActor in
                        guard self?.activeSession === session else { return }
                        FlowyLog.info("VAD silence detected — stopping recording")
                        self?.stopRecording()
                    }
                } : nil
                try speechRecorder.start(
                    deviceUID: config.inputDevice,
                    localeIdentifier: config.recognitionLocaleIdentifier,
                    contextualStrings: dictionaryContextualStrings(config),
                    onPartial: { [weak self] text in
                        Task { @MainActor in
                            guard session.destination == .dictation, self?.activeSession === session,
                                  self?.status == .recording else { return }
                            self?.updateLiveStats(partialText: text)
                            self?.handlePartialRecognition(text)
                        }
                    },
                    onLevel: onLevel,
                    onVADStop: vadStop,
                    vadSilenceSeconds: config.vadSilenceSeconds,
                    completion: completion
                )
            }
            setStatus(.recording)
            onRecordingHUD?(.listening)
            scheduleRecordingTimeout(session)
            if session.destination == .dictation { scheduleStatsTick() }
        } catch {
            activeSession = nil
            lastError = error.localizedDescription
            onRecordingHUD?(.blocked("Check the microphone and the Flowy menu for details."))
            resetRecording()
            FlowyLog.error("Recording start failed: \(error.localizedDescription)")
        }
    }

    func stopRecording() {
        guard status == .recording, let session = activeSession else { return }
        FlowyLog.info("Recording stop requested")
        recordingTimeout?.cancel()
        recordingTimeout = nil
        beginTranscription(session)
        if session.backend == .whisper {
            whisperRecorder.stop()
        } else {
            speechRecorder.stop()
        }
        output?.checkDestination()
    }

    private func beginTranscription(_ session: RecordingSession) {
        if session.destination == .dictation, recordingStoppedAt == nil {
            recordingStoppedAt = Date()
        }
        statsTick?.cancel()
        statsTick = nil
        setStatus(.transcribing)
        onRecordingHUD?(.processing)
        onAudioLevelChanged?(0)
    }

    func clearHistory() {
        history.removeAll()
    }

    private func scheduleRecordingTimeout(_ session: RecordingSession) {
        recordingTimeout?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard self?.activeSession === session else { return }
                self?.stopRecording()
            }
        }
        recordingTimeout = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .seconds(config.maxRecordingSecs),
            execute: item
        )
    }

    private func scheduleStatsTick() {
        statsTick?.cancel()
        guard status == .recording, let session = activeSession else { return }

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.activeSession === session, self.status == .recording else { return }
            self.refreshLiveStats()
            self.scheduleStatsTick()
        }
        statsTick = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    private func handleRecognition(_ result: Result<String, Error>, session: RecordingSession) async {
        guard let outcome = session.finish(result, active: &activeSession) else { return }
        let destination = output
        defer {
            if output === destination { resetRecording() }
        }
        recordingTimeout?.cancel()
        recordingTimeout = nil
        if session.destination == .dictation, status == .recording {
            beginTranscription(session)
        }
        switch outcome {
        case .discarded:
            onRecordingHUD?(.cancelled(checkField: false))
            return
        case .preview(let text):
            practiceTranscript = text
            onRecordingHUD?(.preview)
        case .failure(let message):
            lastError = message
            onRecordingHUD?(.recognitionFailed)
            if session.destination == .dictation { FlowyLog.error("Speech failed: \(message)") }
        case .dictation(let text):
            if let output { await processRecognition(text, destination: output) }
        }
    }

    private var isDisabled: Bool {
        capturedBundleID.map(config.disabledAppBundleIDs.contains) ?? false
    }

    private var effectiveOutputMode: OutputMode {
        OutputModeResolver.effectiveMode(
            configuredMode: config.outputMode,
            capturedBundleID: capturedBundleID,
            clipboardOnlyBundleIDs: config.clipboardOnlyAppBundleIDs,
            accessibilityTrusted: AXIsProcessTrusted()
        )
    }

    private var shouldStreamPartials: Bool {
        OutputModeResolver.shouldStreamPartials(
            liveStreamingEnabled: config.liveStreamingEnabled,
            configuredMode: config.outputMode,
            capturedBundleID: capturedBundleID,
            clipboardOnlyBundleIDs: config.clipboardOnlyAppBundleIDs,
            accessibilityTrusted: AXIsProcessTrusted()
        )
    }

    private func handlePartialRecognition(_ rawText: String) {
        guard streamingEnabledForRecording, status == .recording else { return }
        guard shouldStreamPartials, !isDisabled else {
            output?.invalidate()
            streamingEnabledForRecording = false
            return
        }

        let text = prepareRecognizedText(
            rawText,
            config: config
        )
        guard !text.isEmpty else { return }

        output?.update(text)
    }

    private func warmUpLocalPolishIfNeeded(_ snapshot: AppConfig) {
        let effectivePrompt = LocalPolishResolver.prompt(
            ollamaEnabled: snapshot.ollamaEnabled,
            activeToneID: snapshot.activeToneID,
            customTones: snapshot.customTones,
            fallbackPrompt: snapshot.ollamaPrompt
        )
        guard effectivePrompt != nil else { return }

        ollamaWarmUpTask?.cancel()
        ollamaWarmUpTask = Task {
            let started = Date()
            await OllamaClient.warmUp(
                endpoint: snapshot.ollamaEndpoint,
                model: snapshot.ollamaModel
            )
            guard !Task.isCancelled else { return }
            FlowyLog.info(String(format: "Ollama warm-up latency %.2fs", Date().timeIntervalSince(started)))
        }
    }

    private func resetRecording() {
        recordingTimeout?.cancel()
        recordingTimeout = nil
        capturedBundleID = nil
        output = nil
        recordingStartedAt = nil
        recordingStoppedAt = nil
        latestPartialText = ""
        statsTick?.cancel()
        statsTick = nil
        streamingEnabledForRecording = false
        ollamaWarmUpTask?.cancel()
        ollamaWarmUpTask = nil
        onAudioLevelChanged?(0)
        setStatus(.idle)
    }

    private func processRecognition(_ rawText: String, destination: TextOutput) async {
        FlowyLog.info("Speech result chars=\(rawText.count)")
        let snapshot = config
        var text = prepareRecognizedText(
            rawText,
            config: snapshot
        )
        text = AmendmentRewriter.apply(text)

        // Resolve the effective Ollama prompt: active tone overrides ollamaPrompt.
        // An empty prompt (Raw tone) means skip Ollama entirely.
        let allTones = TonePreset.builtIns + snapshot.customTones
        let activeTone = snapshot.activeToneID.flatMap { id in allTones.first { $0.id == id } }
        let effectivePrompt = LocalPolishResolver.prompt(
            ollamaEnabled: snapshot.ollamaEnabled,
            activeToneID: snapshot.activeToneID,
            customTones: snapshot.customTones,
            fallbackPrompt: snapshot.ollamaPrompt
        )

        if let prompt = effectivePrompt {
            destination.checkDestination()
            let started = Date()
            let toneLabel = activeTone?.name ?? "ollama"
            FlowyLog.info("Ollama enhancement started tone=\(toneLabel) model=\(snapshot.ollamaModel)")
            do {
                let enhanced = try await OllamaClient.enhance(
                    endpoint: snapshot.ollamaEndpoint,
                    model: snapshot.ollamaModel,
                    system: prompt,
                    text: text,
                    timeoutSeconds: LocalPolishResolver.maxBlockingSeconds
                )
                if !enhanced.isEmpty { text = enhanced }
            } catch {
                FlowyLog.warn("Ollama enhancement skipped: \(error.localizedDescription)")
            }
            let latency = Date().timeIntervalSince(started)
            FlowyLog.info(String(format: "Ollama enhancement latency %.2fs", latency))
        }

        guard destination === output, !Task.isCancelled else { return }
        if snapshot.experimentalFeaturesEnabled, snapshot.translationEnabled, let translate = translateText {
            destination.checkDestination()
            let started = Date()
            FlowyLog.info("Translation started target=\(snapshot.translationTargetLanguage)")
            do {
                let translated = try await translate(text, snapshot.translationTargetLanguage)
                if !translated.isEmpty { text = translated }
            } catch {
                FlowyLog.warn("Translation failed: \(error.localizedDescription)")
            }
            FlowyLog.info(String(format: "Translation latency %.2fs", Date().timeIntervalSince(started)))
        }
        guard destination === output, !Task.isCancelled else { return }
        updateDictationStats(finalText: text)

        history.insert(text, at: 0)
        if history.count > config.historySize {
            history.removeLast(history.count - config.historySize)
        }

        guard !isDisabled else {
            lastError = "Flowy is disabled for the original app. Final text saved in History."
            onRecordingHUD?(.delivery(.failed))
            return
        }
        let result = destination.deliver(text, mode: effectiveOutputMode)
        onRecordingHUD?(.delivery(result))
        FlowyLog.info("Delivery result=\(result)")
        switch result {
        case .inserted: break
        case .insertedWithoutCopy:
            lastError = "Inserted. Clipboard copy could not be confirmed."
        case .requested(let copied):
            lastError = "Insertion unconfirmed. Check the original field for partial text before pasting. " +
                (copied ? "Final text copied." : "Final text saved in History.")
        case .copied:
            if config.outputMode != .clipboard {
                lastError = "Final text copied only. Check the original field before pasting."
            }
        case .failed:
            lastError = "Delivery could not be confirmed. Check the original field. Final text saved in History."
        }
    }

    /// The corrected/desired words from the custom dictionary, fed to the
    /// recognizer as contextual strings to bias it toward the user's vocabulary.
    private func dictionaryContextualStrings(_ config: AppConfig) -> [String] {
        Array(Set(
            config.dictionary.values
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        ))
    }

    private func prepareRecognizedText(
        _ rawText: String,
        config: AppConfig
    ) -> String {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        text = DictionaryRewriter.apply(text, dictionary: config.dictionary)
        text = PunctuationRewriter.apply(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateLiveStats(partialText: String) {
        latestPartialText = partialText
        refreshLiveStats()
    }

    private func refreshLiveStats() {
        liveDurationSeconds = currentRecordingDuration()
        liveWordCount = wordCount(in: latestPartialText)
        guard liveWordCount > 0, liveDurationSeconds > 0 else {
            liveWPM = 0
            return
        }
        liveWPM = max(1, Int((Double(liveWordCount) / (liveDurationSeconds / 60)).rounded()))
    }

    private func currentRecordingDuration() -> Double {
        guard let recordingStartedAt else { return 0 }
        return max(1, Date().timeIntervalSince(recordingStartedAt))
    }

    private func finalRecordingDuration() -> Double {
        let end = recordingStoppedAt ?? Date()
        let start = recordingStartedAt ?? end
        return max(1, end.timeIntervalSince(start))
    }

    private func updateDictationStats(finalText: String) {
        let words = wordCount(in: finalText)
        guard words > 0 else { return }

        let duration = finalRecordingDuration()
        let nextStats = stats.addingRecording(words: words, durationSeconds: duration)
        stats = nextStats
        liveWordCount = words
        liveWPM = nextStats.lastWPM
        liveDurationSeconds = duration

        FlowyLog.info("Stats updated words=\(words) wpm=\(nextStats.lastWPM) totalWords=\(stats.totalWords)")
    }

    private func wordCount(in text: String) -> Int {
        text.unicodeScalars.split { scalar in
            !CharacterSet.alphanumerics.contains(scalar)
        }.count
    }

    private func setStatus(_ nextStatus: AppStatus) {
        guard status != nextStatus else { return }
        status = nextStatus
        onStatusChanged?(nextStatus)
    }

    private func applyAutostart(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Autostart update failed: \(error.localizedDescription)")
        }
    }
}
