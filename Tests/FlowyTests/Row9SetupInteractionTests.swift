import XCTest
@testable import Flowy

final class Row9SetupInteractionTests: XCTestCase {
    @MainActor
    func testMicrophoneRequestIsExplicitAndDoesNotChainSpeechRequest() async {
        let rig = Row9SetupRig(microphone: .pending, speech: .pending)
        defer { rig.tearDown() }
        rig.reopen(at: .welcome)
        rig.send(.advance)
        XCTAssertTrue(rig.requests.isEmpty)
        let presentation = rig.surface.presentation
        rig.row(.speechRecognition)?.control?.activate(presentation.onAction)
        XCTAssertTrue(rig.requests.isEmpty)
        rig.row(.microphone)?.control?.activate(presentation.onAction)
        XCTAssertEqual(rig.requests, [.microphone])
        XCTAssertEqual(rig.row(.microphone)?.status, .waiting)
        rig.access.microphone = .allowed
        await rig.deliverPermissionReply()
        XCTAssertEqual(rig.requests, [.microphone])
        XCTAssertEqual(rig.row(.speechRecognition)?.control?.enabled, true)
    }

    @MainActor
    func testDeniedPermissionActionRechecksStateAndOrdersAppleRecovery() async throws {
        let rig = Row9SetupRig(microphone: .denied, speech: .pending)
        defer { rig.tearDown() }
        XCTAssertTrue(rig.requests.isEmpty)
        try rig.assertAccess(continueEnabled: false, clipboard: true)
        rig.send(.permission(.speechRecognition, .request))
        rig.send(.permission(.microphone, .request))
        rig.send(.advance)
        XCTAssertTrue(rig.requests.isEmpty)
        XCTAssertEqual(rig.setup.phase, .access)

        rig.send(.permission(.microphone, .openSettings))
        XCTAssertEqual(rig.opened, [.microphone])
        rig.access.microphone = .allowed
        rig.setup.refreshAccess()
        rig.send(.permission(.speechRecognition, .request))
        rig.send(.permission(.speechRecognition, .request))
        XCTAssertEqual(rig.requests, [.speechRecognition])
        XCTAssertEqual(rig.row(.speechRecognition)?.status, .waiting)
        rig.access.speech = .denied
        await rig.deliverPermissionReply()
        XCTAssertEqual(rig.row(.speechRecognition)?.status, .denied)
        rig.send(.permission(.speechRecognition, .openSettings))
        XCTAssertEqual(rig.opened, [.microphone, .speechRecognition])
        rig.access.speech = .allowed
        rig.setup.refreshAccess()
        try rig.assertAccess(continueEnabled: true, clipboard: true)
        rig.send(.advance)
        XCTAssertEqual(rig.setup.phase, .practice)
        XCTAssertEqual(rig.starts, 0)
    }

    @MainActor
    func testWhisperDeferReopenAndDeviceEvidenceStayPrivate() async throws {
        let rig = Row9SetupRig(backend: .whisper, microphone: .allowed, speech: .denied)
        defer { rig.tearDown() }
        XCTAssertNil(rig.row(.speechRecognition))
        try rig.assertAccess(continueEnabled: true, clipboard: true)
        rig.send(.advance)
        rig.send(.startPractice)
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.setup.microphoneEvidence, .waitingForSignal)
        rig.emitLevel(0)
        rig.emitLevel(.nan)
        XCTAssertEqual(rig.setup.microphoneEvidence, .waitingForSignal)
        rig.emitLevel(0.42)
        XCTAssertEqual(rig.setup.microphoneEvidence, .signalDetected)
        rig.send(.advance)
        XCTAssertEqual(rig.setup.phase, .practice)
        rig.send(.setUpLater)
        XCTAssertEqual(rig.closed, 1)
        XCTAssertEqual(rig.discards, 1)
        XCTAssertNil(rig.practiceTranscript)
        XCTAssertEqual(rig.setup.microphoneEvidence, .notChecked)
        rig.emitLevel(0.5)
        XCTAssertEqual(rig.setup.microphoneEvidence, .notChecked)
        XCTAssertEqual(rig.forwardedLevels.last, 0.5)

        rig.reopen()
        rig.send(.advance)
        rig.send(.startPractice)
        rig.send(.stopPractice)
        XCTAssertEqual(rig.stops, 1)
        XCTAssertEqual(rig.setup.microphoneEvidence, .noSignal)
        rig.finish(transcript: "Dummy preview only")
        guard case .practice(_, .result(let preview)) = rig.surface.presentation.step else {
            return XCTFail("Expected the current private preview, not a completion without text.")
        }
        XCTAssertEqual(preview, "Dummy preview only")
        rig.send(.advance)
        XCTAssertNil(rig.practiceTranscript)
        XCTAssertEqual(rig.setup.phase, .finish)
        XCTAssertEqual(rig.starts, 2)
        rig.send(.finish)
        XCTAssertEqual(rig.completed, 1)
    }

    @MainActor
    func testUnavailableMicAndPermissionRevocationRecoverWithoutStartingTwice() async {
        let rig = Row9SetupRig()
        defer { rig.tearDown() }
        rig.send(.advance)
        rig.startFailure = "No input device."
        rig.send(.startPractice)
        XCTAssertEqual(rig.setup.microphoneEvidence, .unavailable)
        guard case .practice(_, .failed(let error)) = rig.surface.presentation.step else {
            return XCTFail("Expected a retryable start error.")
        }
        XCTAssertEqual(error, "No input device.")
        rig.startFailure = nil
        rig.send(.startPractice)
        rig.send(.startPractice)
        XCTAssertEqual(rig.starts, 2)
        rig.access.microphone = .denied
        rig.setup.refreshAccess()
        XCTAssertEqual(rig.setup.phase, .access)
        XCTAssertEqual(rig.discards, 1)
        XCTAssertEqual(rig.setup.microphoneEvidence, .notChecked)
        rig.send(.startPractice)
        rig.send(.advance)
        XCTAssertEqual(rig.starts, 2)
        XCTAssertEqual(rig.setup.phase, .access)
    }

    @MainActor
    func testSetupAndSettingsKeepUsingRegisteredModeWhileAnEditIsPending() async {
        let rig = Row9SetupRig()
        defer { rig.tearDown() }
        rig.send(.advance)
        guard case .practice(.available(let instructions), _) = rig.surface.presentation.step else {
            return XCTFail("Expected instructions for the existing registration.")
        }
        XCTAssertEqual(instructions, "Tap Control + F8 to start. Tap again to stop.")
        let editor = SettingsShortcutEditor(keys: .constant("Alt+Space"), mode: .constant(.hold),
                                            effective: rig.shortcut)
        XCTAssertTrue(editor.summary.hasPrefix("Still registered: Ctrl+F8"))
        rig.shortcut = nil
        guard case .practice(.unavailable, .ready) = rig.surface.presentation.step else {
            return XCTFail("An unavailable shortcut must not disable button practice.")
        }
    }
}

@MainActor
final class Row9SetupRig: OnboardingPractice {
    private(set) var setup: SetupSession!
    var config: AppConfig
    var access: OnboardingAccess
    var shortcut: RegisteredShortcut? = .init(keys: "Ctrl+F8", mode: .toggle)
    var status: AppStatus = .idle
    var practiceTranscript: String?
    var lastError: String?
    var onAudioLevelChanged: ((Double) -> Void)?
    var startFailure: String?
    private(set) var requests: [SetupPermission] = []
    private(set) var opened: [SetupPermission] = []
    private(set) var starts = 0, stops = 0, discards = 0, closed = 0, completed = 0
    private(set) var forwardedLevels: [Double] = []
    private var reply: (() -> Void)?
    private var ownsPracticeCapture = false

    init(backend: RecognitionBackend = .apple, microphone: SetupPermissionStatus = .allowed,
         speech: SetupPermissionStatus = .allowed) {
        config = AppConfig()
        config.recognitionBackend = backend
        access = .init(microphone: microphone, speech: speech, accessibility: .off)
        onAudioLevelChanged = { [weak self] in self?.forwardedLevels.append($0) }
        reopen()
    }

    func reopen(at phase: SetupSession.Phase = .access) {
        setup = SetupSession(model: self, phase: phase, permissions: .init(
            read: { [unowned self] in access },
            request: { [unowned self] permission, completion in
                requests.append(permission)
                reply = completion
            },
            openSettings: { [unowned self] in opened.append($0) }
        ))
    }

    func tearDown() {
        setup.discard()
        setup = nil
    }

    var surface: OnboardingSurface {
        OnboardingSurface(setup: setup, effectiveShortcut: shortcut,
                          delivery: config.deliveryDescription(trusted: access.accessibility == .allowed),
                          close: { self.closed += 1 }, complete: { self.completed += 1 })
    }

    func send(_ action: SetupPresentation.Action) {
        // Reuse the exact callback the native view gives to each SetupPresentation control.
        surface.presentation.onAction(action)
    }

    func row(_ permission: SetupPermission) -> SetupPresentation.PermissionRow? {
        guard case .access(_, let rows, _, _) = surface.presentation.step else { return nil }
        return rows.first { $0.id == permission }
    }

    func assertAccess(continueEnabled: Bool, clipboard: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard case .access(_, _, let allowed, let clipboardOnly) = surface.presentation.step else {
            return XCTFail("Expected access step", file: file, line: line)
        }
        XCTAssertEqual(allowed, continueEnabled, file: file, line: line)
        XCTAssertEqual(clipboardOnly, clipboard, file: file, line: line)
    }

    func deliverPermissionReply() async {
        reply?()
        reply = nil
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func refreshPermissions() {}
    func startPracticeRecording() {
        starts += 1
        lastError = startFailure
        practiceTranscript = nil
        if startFailure == nil {
            ownsPracticeCapture = true
            setStatus(.recording)
        }
    }
    func stopRecording() {
        stops += 1
        setStatus(.transcribing)
    }
    func discardPracticeRecording() {
        discards += 1
        practiceTranscript = nil
        if ownsPracticeCapture {
            ownsPracticeCapture = false
            setStatus(.idle)
        }
    }
    func emitLevel(_ level: Double) { onAudioLevelChanged?(level) }
    func finish(transcript: String) {
        ownsPracticeCapture = false
        practiceTranscript = transcript
        setStatus(.idle)
    }
    func beginOrdinaryWork(at next: AppStatus) {
        setStatus(.recording)
        if next == .transcribing { setStatus(.transcribing) }
    }
    private func setStatus(_ next: AppStatus) {
        status = next
        setup.statusChanged(next)
    }
}
