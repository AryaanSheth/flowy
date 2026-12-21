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
    let pipeline: TranscriptPipeline?
    private var discarded = false

    init(destination: Destination, backend: RecognitionBackend, pipeline: TranscriptPipeline? = nil) {
        self.destination = destination
        self.backend = backend
        self.pipeline = destination == .dictation ? pipeline : nil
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
    @Published private(set) var lastTranscript: TranscriptResult?
    @Published private(set) var config: AppConfig
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var historyError: String?
    private let historyStore = TranscriptHistory(directory: AppConfig.configURL.deletingLastPathComponent())
    private var latestHistoryID: UUID?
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
    private var processing: Task<TranscriptResult?, Never>?

    init(config: AppConfig = .load()) {
        self.config = config
        self.stats = .load()
        do {
            history = try historyStore.migrate(from: .standard)
        } catch {
            historyError = "Could not open local history. Existing history was not changed."
        }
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

    func saveConfig(_ nextConfig: AppConfig, preloadRecognition: Bool = true) throws {
        let oldConfig = config
        let clean = nextConfig.sanitized()
        try clean.save()
        config = clean
        if !clean.ollamaEnabled { ollamaWarmUpTask?.cancel() }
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

        if preloadRecognition, clean.recognitionBackend == .apple,
           oldConfig.recognitionBackend != .apple || oldConfig.recognitionLocaleIdentifier != clean.recognitionLocaleIdentifier {
            warmUpAuthorizedRecognition()
        }

        // Preload (and on first use, download) the Whisper model when the user
        // switches to it or picks a different model, so the first recording isn't slow.
        if preloadRecognition, clean.recognitionBackend == .whisper,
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

    func startApprovedCLIRecording() -> RecordingSession? {
        guard captureAvailable else { return nil }
        startRecording(destination: .dictation, requestPermissionsOnDenial: false)
        return activeDictationRecording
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

    var captureAvailable: Bool { status == .idle && activeSession == nil }
    var activeDictationRecording: RecordingSession? {
        guard status == .recording, activeSession?.destination == .dictation else { return nil }
        return activeSession
    }
    var onWillBeginCapture: (() -> Void)?

    private func startRecording(destination: RecordingSession.Destination, requestPermissionsOnDenial: Bool = true) {
        guard captureAvailable else { return }

        if destination == .practice { practiceTranscript = nil }
        lastError = nil
        onRecordingHUD?(.starting)
        FlowyLog.info("Recording start requested")
        refreshPermissions()
        if let reason = permissions.recordingBlock(for: config.recognitionBackend) {
            lastError = reason
            onRecordingHUD?(.blocked(reason))
            FlowyLog.warn("Recording blocked: \(reason)")
            if destination == .dictation && requestPermissionsOnDenial { requestInitialPermissions() }
            return
        }

        if destination == .dictation, !prepareDictation() {
            onRecordingHUD?(.blocked("Check the Flowy menu for details."))
            return
        }
        let pipeline = destination == .dictation ? TranscriptPipeline(config: config, bundleID: capturedBundleID) : nil
        let session = RecordingSession(destination: destination, backend: config.recognitionBackend, pipeline: pipeline)
        activeSession = session
        if let pipeline, pipeline.prompt != nil { warmUpLocalPolish(pipeline.config) }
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
        return true
    }

    private func beginCapture(_ session: RecordingSession) {
        // The session already reserves input. Release meeting capture even if startup throws.
        onWillBeginCapture?()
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
                try whisperRecorder.start(
                    deviceUID: config.inputDevice,
                    model: config.whisperModel,
                    onLevel: onLevel,
                    completion: completion
                )
            } else {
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
                    contextualStrings: session.pipeline?.contextualStrings ?? [],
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
            let engine = session.backend == .whisper ? "(whisper) model=\(config.whisperModel) " : ""
            FlowyLog.info("Recording started \(engine)inputDevice=\(config.inputDevice ?? "default")")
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
        guard updateHistory(.clear) else { return }
        clearTranscriptRecovery()
    }

    func deleteHistoryEntry(_ id: UUID) {
        guard updateHistory(.delete(id)) else { return }
        if latestHistoryID == id { clearTranscriptRecovery() }
    }

    private func clearTranscriptRecovery() {
        latestHistoryID = nil
        lastTranscript = nil
    }

    @discardableResult
    private func updateHistory(_ change: TranscriptHistory.Change) -> Bool {
        do {
            history = try historyStore.apply(change, legacyDefaults: .standard)
            historyError = nil
            return true
        } catch {
            historyError = "Could not save local history. Existing history was not changed."
            return false
        }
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
            if let output, let pipeline = session.pipeline {
                await processRecognition(text, destination: output, pipeline: pipeline)
            }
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

        guard let text = activeSession?.pipeline?.partial(rawText), !text.isEmpty else { return }

        output?.update(text)
    }

    private func warmUpLocalPolish(_ snapshot: AppConfig) {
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
        processing?.cancel()
        processing = nil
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

    private func processRecognition(_ rawText: String, destination: TextOutput, pipeline: TranscriptPipeline) async {
        FlowyLog.info("Speech result chars=\(rawText.count)")
        let snapshot = pipeline.config
        let task = Task<TranscriptResult?, Never> {
            return await pipeline.finish(rawText, current: {
                guard self.output === destination else { return nil }
                var live = self.config
                if self.isDisabled {
                    live.ollamaEnabled = false
                    live.translationEnabled = false
                }
                return live
            }, polish: { text, prompt in
                guard self.output === destination, self.config.ollamaEnabled, !self.isDisabled else {
                    throw CancellationError()
                }
                destination.checkDestination()
                return try await OllamaClient.enhance(endpoint: snapshot.ollamaEndpoint, model: snapshot.ollamaModel,
                                                      system: prompt, text: text,
                                                      timeoutSeconds: LocalPolishResolver.maxBlockingSeconds)
            }, translate: translateText.map { translate in
                { text, target in
                    guard self.output === destination, self.config.translationEnabled,
                          self.config.experimentalFeaturesEnabled, !self.isDisabled else { throw CancellationError() }
                    destination.checkDestination()
                    return try await translate(text, target)
                }
            })
        }
        processing = task
        guard let transcript = await task.value, destination === output, !Task.isCancelled else { return }
        lastTranscript = transcript
        let text = transcript.text
        updateDictationStats(finalText: text)

        latestHistoryID = nil
        if snapshot.saveTranscriptHistory && config.saveTranscriptHistory {
            let entry = HistoryEntry(text: text, original: transcript.original)
            if updateHistory(.append(entry, limit: config.historySize)) { latestHistoryID = entry.id }
        }
        let recovery = latestHistoryID == nil
            ? "Open History → Latest recording." : "Final text saved in History."

        guard !isDisabled else {
            lastError = "Flowy is disabled for the original app. \(recovery)"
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
                (copied ? "Final text copied." : recovery)
        case .copied:
            if config.outputMode != .clipboard {
                lastError = "Final text copied only. Check the original field before pasting."
            }
        case .failed:
            lastError = "Delivery could not be confirmed. Check the original field. \(recovery)"
        }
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
