import AppKit
import AVFoundation
import Speech
import SwiftUI

extension AppConfig {
    var shortcutInstructions: String {
        let keys = hotkey.split(separator: "+").map { part -> String in
            switch part.lowercased() {
            case "alt", "opt", "option": return "Option"
            case "cmd", "command", "meta": return "Command"
            case "ctrl", "control": return "Control"
            case "cmdorctrl", "commandorcontrol": return "Command or Control"
            default: return String(part)
            }
        }.joined(separator: " + ")
        switch hotkeyMode {
        case .hold: return "Hold \(keys) while speaking, then release to stop. Or tap once to start and again to stop."
        case .toggle: return "Tap \(keys) to start. Tap again to stop."
        }
    }

    func deliveryDescription(trusted: Bool) -> String {
        if outputMode == .clipboard || !trusted {
            return "Clipboard only. After transcription, press Command + V to paste."
        }
        let timing = liveStreamingEnabled && recognitionBackend == .apple
            ? "Flowy can insert words as you speak."
            : "Flowy tries to insert the final text after you stop."
        let copy = outputMode == .typeAndClipboard ? " It also copies the final text." : ""
        return timing + copy + " In clipboard-only apps, paste with Command + V."
    }
}

struct AccessChecklist: View {
    @ObservedObject var model: AppModel
    let backend: RecognitionBackend
    @State private var requesting: Permission?

    private enum Permission: String {
        case microphone = "Microphone"
        case speech = "Speech Recognition"
        case accessibility = "Accessibility"

        var status: Status {
            switch self {
            case .microphone:
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: return .allowed
                case .denied: return .denied
                case .notDetermined: return .pending
                case .restricted: return .restricted
                @unknown default: return .restricted
                }
            case .speech:
                switch SFSpeechRecognizer.authorizationStatus() {
                case .authorized: return .allowed
                case .denied: return .denied
                case .notDetermined: return .pending
                case .restricted: return .restricted
                @unknown default: return .restricted
                }
            case .accessibility:
                return AXIsProcessTrusted() ? .allowed : .optional
            }
        }

        var reason: String {
            switch self {
            case .microphone: return "Lets Flowy hear you while recording."
            case .speech: return "Lets Apple recognize speech on this Mac."
            case .accessibility: return "Optional for insertion. Skip it to copy text and paste manually with Command + V."
            }
        }
    }

    private enum Status: String {
        case allowed = "Allowed"
        case denied = "Denied"
        case pending = "Not requested"
        case restricted = "Restricted"
        case optional = "Off"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(.microphone)
            if backend == .apple {
                Divider()
                row(.speech)
            }
            Divider()
            row(.accessibility)
        }
    }

    private func row(_ permission: Permission) -> some View {
        let status = permission.status
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(permission.rawValue).font(.headline)
                Spacer()
                Text(requesting == permission ? "Waiting…" : status.rawValue)
                    .foregroundStyle(.secondary)
                if status == .pending || status == .denied || status == .optional {
                    Button(status == .pending ? "Allow" : "Open Settings") {
                        act(on: permission)
                    }
                    .accessibilityLabel(status == .pending ? "Allow \(permission.rawValue)" : "Open \(permission.rawValue) Settings")
                    .disabled(requesting != nil)
                }
            }
            Text(permission.reason).foregroundStyle(.secondary)
            if status == .denied || status == .optional {
                Text("System Settings → Privacy & Security → \(permission.rawValue): turn on Flowy\(permission == .accessibility ? " or add it with +" : "").")
            } else if status == .restricted {
                Text("macOS prevents changes here. Check Screen Time restrictions or contact your administrator.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func act(on permission: Permission) {
        switch permission.status {
        case .pending:
            requesting = permission
            let finish = {
                DispatchQueue.main.async {
                    requesting = nil
                    model.refreshPermissions()
                }
            }
            switch permission {
            case .microphone: AVCaptureDevice.requestAccess(for: .audio) { _ in finish() }
            case .speech: SFSpeechRecognizer.requestAuthorization { _ in finish() }
            case .accessibility: break
            }
        case .denied:
            let pane = permission == .speech ? "Privacy_SpeechRecognition" : "Privacy_Microphone"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        case .optional:
            TextOutput.openAccessibilitySettings()
        case .allowed, .restricted:
            model.refreshPermissions()
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var setup: SetupSession
    let close: () -> Void
    let complete: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var teal: Color {
        scheme == .dark ? Color(red: 0.10, green: 0.80, blue: 0.72) : Color(red: 0, green: 0.40, blue: 0.37)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.title).foregroundStyle(teal).accessibilityHidden(true)
                Text("Flowy").font(.title2.bold())
                Spacer()
                Text("Step \(setup.phase.rawValue + 1) of 4 · \(setup.phase.title)")
                    .font(.headline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28).padding(.vertical, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch setup.phase {
                    case .welcome:
                        heading("Welcome to Flowy", "Turn your voice into text on this Mac. No account required. Try a short phrase that stays in this window.")
                        detail("mic", "Choose what to allow", "Check access for \(model.config.recognitionBackend.title). Accessibility is optional.")
                        detail("text.bubble", "Try your shortcut", "Practice without typing into another app, changing the clipboard or saving to history.")
                        detail("menubar.rectangle", "Come back anytime", "Choose Permissions & Setup from the Flowy microphone menu in the menu bar.")
                    case .access:
                        heading("Check access", "For \(model.config.recognitionBackend.title). Return here after changing System Settings.")
                        AccessChecklist(model: model, backend: model.config.recognitionBackend)
                    case .practice:
                        practice
                    case .finish:
                        heading("Dictate in another app", "Place the cursor in a text field where you want to write.")
                        shortcut
                        detail("doc.on.clipboard", "Where your words go", model.config.deliveryDescription(trusted: model.permissions.accessibilityTrusted))
                        detail("menubar.rectangle", "Find Flowy in the menu bar", "Click the microphone for Settings or Permissions & Setup. Flowy has no Dock icon.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
            }
            .id(setup.phase)
            Divider()
            HStack(spacing: 12) {
                Button("Set Up Later", action: close).keyboardShortcut(.cancelAction)
                Spacer()
                if setup.phase != .welcome {
                    Button("Back") { setup.back() }
                }
                switch setup.phase {
                case .welcome:
                    Button("Get Started") { setup.phase = .access }.keyboardShortcut(.defaultAction)
                case .access:
                    Button(model.permissions.accessibilityTrusted ? "Continue" : "Continue with Clipboard") {
                        setup.phase = .practice
                    }
                    .disabled(!hasAccess)
                    .keyboardShortcut(.defaultAction)
                case .practice:
                    Button(model.practiceTranscript == nil ? "Skip Practice" : "Continue") {
                        setup.discard()
                        setup.phase = .finish
                    }
                    .disabled(setup.capturing)
                case .finish:
                    Button("Finish & Open Settings", action: complete).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: hasAccess) { allowed in
            if !allowed && (setup.phase == .practice || setup.phase == .finish) {
                setup.discard()
                setup.phase = .access
            }
        }
    }

    private var hasAccess: Bool {
        model.permissions.microphoneAuthorized && (model.config.recognitionBackend != .apple || model.permissions.speechAuthorized)
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.title3).foregroundStyle(.secondary)
        }
    }

    private func detail(_ icon: String, _ title: String, _ description: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(teal).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description).foregroundStyle(.secondary)
            }
        }
    }

    private var shortcut: some View {
        detail("keyboard", setup.shortcutAvailable ? "Your shortcut" : "Shortcut unavailable",
               setup.shortcutAvailable ? model.config.shortcutInstructions : "Choose another shortcut in Flowy Settings → Record.")
    }

    @ViewBuilder
    private var practice: some View {
        heading("Try it here", "Practice is optional. Nothing is pasted, copied or saved to history. Leaving this step clears the preview.")
        shortcut
        Text("Start with this window active. A new recording started in another app is ordinary dictation.")
            .foregroundStyle(.secondary)
        HStack {
            Button {
                if setup.capturing { model.stopRecording() } else { setup.start() }
            } label: {
                Label(setup.capturing ? "Stop Practice" : (setup.attempted ? "Try Again" : "Start Practice"),
                      systemImage: setup.capturing ? "stop.fill" : "mic.fill")
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(model.status != .idle && !(setup.capturing && model.status == .recording))
            if setup.attempted {
                Button("Discard") { setup.discard() }
            }
        }
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("Temporary preview").font(.headline).foregroundStyle(teal)
                if setup.capturing {
                    Text(model.status == .recording ? "Listening…" : "Transcribing…")
                } else if model.status != .idle {
                    Text("Waiting for the current recording to finish…")
                } else if let transcript = model.practiceTranscript {
                    Text(transcript).font(.title3)
                } else if setup.attempted, let error = model.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Text("Review access with Back, or change language or engine in Flowy Settings → Record.")
                } else {
                    Text("Try saying “Let’s meet tomorrow at noon.”").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .padding(8)
        }
    }
}
