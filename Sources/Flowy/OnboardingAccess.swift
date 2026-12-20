import AppKit
import AVFoundation
import Speech

typealias SetupPermission = SetupPresentation.Permission
typealias SetupPermissionStatus = SetupPresentation.PermissionStatus

struct OnboardingAccess {
    var microphone: SetupPermissionStatus
    var speech: SetupPermissionStatus
    var accessibility: SetupPermissionStatus

    func canPractice(with backend: RecognitionBackend) -> Bool {
        microphone == .allowed && (backend != .apple || speech == .allowed)
    }

    func rows(for backend: RecognitionBackend, waiting: SetupPermission?) -> [SetupPresentation.PermissionRow] {
        let permissions: [SetupPermission] = backend == .apple
            ? [.microphone, .speechRecognition, .accessibility] : [.microphone, .accessibility]
        return permissions.map { permission in
            let (status, explanation) = switch permission {
            case .microphone: (microphone, "Lets Flowy hear you while recording.")
            case .speechRecognition: (speech, "Lets Apple recognize speech. Allow the microphone first.")
            case .accessibility: (accessibility, "Optional. Without it, paste from the clipboard with Command + V.")
            }
            var row = SetupPresentation.PermissionRow(id: permission, status: waiting == permission ? .waiting : status,
                                                      explanation: explanation)
            switch row.status {
            case .pending, .denied, .off:
                row.action = status == .pending ? .request : .openSettings
                row.actionEnabled = waiting == nil
                    && (permission != .speechRecognition || microphone == .allowed)
                if status != .pending {
                    row.recovery = "In System Settings → Privacy & Security → \(permission.rawValue), turn on Flowy."
                }
            case .restricted:
                row.recovery = "Check Screen Time restrictions or contact your administrator."
            case .allowed, .waiting:
                break
            }
            return row
        }
    }

    static func current() -> Self {
        let microphone: SetupPermissionStatus = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .denied: .denied
        case .notDetermined: .pending
        case .restricted: .restricted
        @unknown default: .restricted
        }
        let speech: SetupPermissionStatus = switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .allowed
        case .denied: .denied
        case .notDetermined: .pending
        case .restricted: .restricted
        @unknown default: .restricted
        }
        return Self(microphone: microphone, speech: speech, accessibility: AXIsProcessTrusted() ? .allowed : .off)
    }

    static func request(_ permission: SetupPermission, completion: @escaping () -> Void) {
        switch permission {
        case .microphone: AVCaptureDevice.requestAccess(for: .audio) { _ in completion() }
        case .speechRecognition: SFSpeechRecognizer.requestAuthorization { _ in completion() }
        case .accessibility: completion()
        }
    }

    @MainActor static func openSettings(_ permission: SetupPermission) {
        switch permission {
        case .accessibility: TextOutput.openAccessibilitySettings()
        case .microphone, .speechRecognition:
            let pane = permission == .microphone ? "Privacy_Microphone" : "Privacy_SpeechRecognition"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
