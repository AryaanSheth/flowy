import AppKit
import SwiftUI

struct RegisteredShortcut: Equatable {
    let keys: String
    let mode: HotkeyMode

    var instructions: String {
        let names = keys.split(separator: "+").map { part -> String in
            switch part.lowercased() {
            case "alt", "opt", "option": return "Option"
            case "cmd", "command", "meta": return "Command"
            case "ctrl", "control": return "Control"
            case "cmdorctrl", "commandorcontrol": return "Command or Control"
            default: return String(part)
            }
        }.joined(separator: " + ")
        switch mode {
        case .hold: return "Hold \(names) while speaking, then release to stop. Or tap once to start and again to stop."
        case .toggle: return "Tap \(names) to start. Tap again to stop."
        }
    }
}

@MainActor
final class RegisteredShortcutState: ObservableObject {
    @Published var effective: RegisteredShortcut?
}

extension AppConfig {
    func deliveryDescription(trusted: Bool) -> String {
        if outputMode == .clipboard || !trusted {
            return "Clipboard only. After transcription, press Command + V to paste."
        }
        let timing = liveStreamingEnabled && recognitionBackend == .apple
            ? "Flowy can insert words as you speak in supported text fields."
            : "Flowy tries to insert the final text in supported fields after you stop."
        let copy = outputMode == .typeAndClipboard ? " It also copies the final text." : ""
        return timing + copy + " In clipboard-only apps, paste with Command + V."
    }
}

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var setup: SetupSession
    @ObservedObject var shortcut: RegisteredShortcutState
    let close: () -> Void
    let complete: () -> Void

    var body: some View {
        OnboardingSurface(setup: setup, effectiveShortcut: shortcut.effective,
                          delivery: model.config.deliveryDescription(trusted: model.permissions.accessibilityTrusted),
                          close: close, complete: complete)
            .onChange(of: model.permissions.microphoneAuthorized) { _ in setup.refreshAccess() }
            .onChange(of: model.permissions.speechAuthorized) { _ in setup.refreshAccess() }
            .onChange(of: model.permissions.accessibilityTrusted) { _ in setup.refreshAccess() }
            .onChange(of: model.config.recognitionBackend) { _ in setup.refreshAccess() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                setup.refreshAccess()
            }
    }
}

struct OnboardingSurface: View {
    @ObservedObject var setup: SetupSession
    let effectiveShortcut: RegisteredShortcut?
    let delivery: String
    let close: () -> Void
    let complete: () -> Void

    var presentation: SetupPresentation {
        SetupPresentation(step: setup.step(shortcut: effectiveShortcut, delivery: delivery)) {
            setup.handle($0, close: close, complete: complete)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            presentation
            if setup.phase == .practice {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: FloweyDesign.Space.related) {
                    Text("Microphone check").font(.callout.bold())
                    Text(setup.microphoneEvidence.description).font(.callout).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, FloweyDesign.Space.section)
                .padding(.vertical, FloweyDesign.Space.related)
                .accessibilityElement(children: .combine)
            }
        }
        .background(FloweyDesign.canvas)
    }
}
