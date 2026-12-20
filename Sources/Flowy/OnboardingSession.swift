import SwiftUI

@MainActor
protocol OnboardingPractice: AnyObject {
    var config: AppConfig { get }
    var status: AppStatus { get }
    var practiceTranscript: String? { get }
    var lastError: String? { get }
    var onAudioLevelChanged: ((Double) -> Void)? { get set }
    func refreshPermissions()
    func startPracticeRecording()
    func stopRecording()
    func discardPracticeRecording()
}

extension AppModel: OnboardingPractice {}

@MainActor
final class SetupSession: ObservableObject {
    enum Phase { case welcome, access, practice, finish }

    enum MicrophoneEvidence: Equatable {
        case notChecked, waitingForSignal, signalDetected, noSignal, unavailable

        var description: String {
            switch self {
            case .notChecked: return "Start private practice, then speak to check your microphone."
            case .waitingForSignal: return "Private capture is active. Speak to check for a signal."
            case .signalDetected: return "Microphone signal detected during this practice."
            case .noSignal: return "No signal was detected during this practice. Check your input and try again."
            case .unavailable: return "No microphone check is available for this attempt."
            }
        }
    }

    struct AccessActions {
        let read: () -> OnboardingAccess
        let request: (SetupPermission, @escaping () -> Void) -> Void
        let openSettings: @MainActor (SetupPermission) -> Void

        static let system = Self(read: OnboardingAccess.current, request: OnboardingAccess.request,
                                 openSettings: OnboardingAccess.openSettings)
    }

    @Published private(set) var phase: Phase
    @Published private(set) var capturing = false
    @Published private(set) var microphoneEvidence: MicrophoneEvidence = .notChecked
    @Published private var access: OnboardingAccess
    @Published private var waiting: SetupPermission?
    @Published private var status: AppStatus
    @Published private var result: SetupPresentation.PracticePreview?
    private let model: any OnboardingPractice
    private let permissions: AccessActions
    private var restoreAudioObserver: (() -> Void)?

    init(model: any OnboardingPractice, phase: Phase, permissions: AccessActions = .system) {
        self.model = model
        self.phase = phase
        self.permissions = permissions
        access = permissions.read()
        status = model.status
    }

    func step(shortcut registered: RegisteredShortcut?, delivery: String) -> SetupPresentation.Step {
        let shortcut = registered.map { SetupPresentation.Shortcut.available(instructions: $0.instructions) } ?? .unavailable
        switch phase {
        case .welcome: return .welcome
        case .access:
            return .access(backend: model.config.recognitionBackend.title, permissions: permissionRows,
                           canContinue: canPractice && waiting == nil,
                           clipboardOnly: model.config.outputMode == .clipboard || access.accessibility != .allowed)
        case .practice: return .practice(shortcut: shortcut, preview: preview)
        case .finish:
            let start = registered == nil ? "Choose Start Recording from the Flowy menu."
                : "Use your shortcut, or choose Start Recording from the Flowy menu."
            return .finish(shortcut: shortcut, delivery: """
                Optional walkthrough: when you’re ready, open a scratch document and select a safe text field. \
                \(start) \(delivery) \
                Setup won’t open an app, record or insert anything for you.
                """)
        }
    }

    private var preview: SetupPresentation.PracticePreview {
        switch (capturing, status) {
        case (true, .idle): return .starting
        case (true, .recording): return .listening
        case (true, .transcribing): return .transcribing
        case (false, .idle): return result ?? .ready
        case (false, _): return .waiting
        }
    }

    private var canPractice: Bool { access.canPractice(with: model.config.recognitionBackend) }

    private var permissionRows: [SetupPresentation.PermissionRow] {
        access.rows(for: model.config.recognitionBackend, waiting: waiting)
    }

    func refreshAccess() {
        access = permissions.read()
        if !canPractice && (phase == .practice || phase == .finish) {
            discard()
            phase = .access
        }
    }

    func start() {
        guard phase == .practice, model.status == .idle, !capturing else { return }
        refreshAccess()
        guard canPractice else { return }
        result = nil
        capturing = true
        microphoneEvidence = .waitingForSignal
        let previous = model.onAudioLevelChanged
        restoreAudioObserver = { [weak model] in model?.onAudioLevelChanged = previous }
        model.onAudioLevelChanged = { [weak self] level in
            previous?(level)
            guard let self, self.capturing, self.model.status == .recording,
                  self.microphoneEvidence == .waitingForSignal, level.isFinite, level > 0 else { return }
            self.microphoneEvidence = .signalDetected
        }
        model.startPracticeRecording()
        // Start may fail synchronously without changing AppStatus.
        if capturing, model.status == .idle { statusChanged(.idle) }
    }

    func statusChanged(_ status: AppStatus) {
        let prior = self.status
        self.status = status
        switch status {
        case .idle where capturing:
            capturing = false
            releaseAudioObserver()
            if microphoneEvidence == .waitingForSignal {
                microphoneEvidence = prior == .idle ? .unavailable : .noSignal
            }
            if let text = model.practiceTranscript {
                result = .result(text)
            } else if let error = model.lastError {
                result = .failed(error)
            }
        case .recording where !capturing:
            result = nil
            microphoneEvidence = .notChecked
        case .transcribing where capturing && microphoneEvidence == .waitingForSignal:
            microphoneEvidence = .noSignal
        default: break
        }
    }

    func discard() {
        // Ordinary recording resets the presentation, not the model's private preview.
        let hasPrivateAttempt = capturing || model.practiceTranscript != nil
        capturing = false
        result = nil
        microphoneEvidence = .notChecked
        releaseAudioObserver()
        if hasPrivateAttempt { model.discardPracticeRecording() }
    }

    private func releaseAudioObserver() {
        restoreAudioObserver?()
        restoreAudioObserver = nil
    }

    func handle(_ action: SetupPresentation.Action, close: () -> Void, complete: () -> Void) {
        switch action {
        case .setUpLater:
            discard()
            close()
        case .back:
            switch phase {
            case .welcome: break
            case .access: phase = .welcome
            case .practice:
                discard()
                phase = .access
            case .finish: phase = .practice
            }
        case .advance:
            switch phase {
            case .welcome:
                refreshAccess()
                phase = .access
            case .access:
                refreshAccess()
                if canPractice && waiting == nil { phase = .practice }
            case .practice where !capturing:
                refreshAccess()
                guard phase == .practice else { return }
                discard()
                phase = .finish
            case .practice, .finish: break
            }
        case .finish:
            guard phase == .finish else { return }
            refreshAccess()
            if phase == .finish { complete() }
        case let .permission(permission, requestedAction):
            guard phase == .access else { return }
            refreshAccess()
            guard permissionRows.contains(where: {
                $0.id == permission && $0.action == requestedAction && $0.actionEnabled
            }) else { return }
            switch requestedAction {
            case .openSettings: permissions.openSettings(permission)
            case .request:
                waiting = permission
                permissions.request(permission) { [weak self] in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.waiting = nil
                        self.model.refreshPermissions()
                        self.refreshAccess()
                    }
                }
            }
        case .startPractice:
            start()
        case .stopPractice:
            if capturing && model.status == .recording { model.stopRecording() }
        case .discardPractice:
            if phase == .practice { discard() }
        }
    }
}
