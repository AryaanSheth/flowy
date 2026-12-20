import SwiftUI

struct SetupPresentation: View {
    enum Step {
        case welcome
        case access(backend: String, permissions: [PermissionRow], canContinue: Bool, clipboardOnly: Bool)
        case practice(shortcut: Shortcut, preview: PracticePreview)
        case finish(shortcut: Shortcut, delivery: String)

        fileprivate var position: Int {
            switch self {
            case .welcome: return 1
            case .access: return 2
            case .practice: return 3
            case .finish: return 4
            }
        }

        fileprivate var name: String {
            switch self {
            case .welcome: return "Welcome"
            case .access: return "Access"
            case .practice: return "Practice"
            case .finish: return "Finish"
            }
        }
    }

    enum Permission: String {
        case microphone = "Microphone"
        case speechRecognition = "Speech Recognition"
        case accessibility = "Accessibility"
    }

    enum PermissionStatus: String {
        case allowed = "Allowed"
        case pending = "Not requested"
        case waiting = "Waiting…"
        case denied = "Denied"
        case restricted = "Restricted"
        case off = "Off · Optional"
    }

    enum PermissionAction: Equatable {
        case request, openSettings
    }

    struct PermissionRow: Identifiable {
        let id: Permission
        let status: PermissionStatus
        let explanation: String
        var recovery: String?
        var action: PermissionAction?
        var actionEnabled = true

        var control: Control? {
            action.map { action in
                Control(
                    title: action == .request ? "Allow" : "Open Settings",
                    action: .permission(id, action),
                    enabled: actionEnabled
                )
            }
        }
    }

    enum Shortcut {
        case available(instructions: String)
        case unavailable
    }

    enum PracticePreview {
        case ready, starting, listening, transcribing, waiting
        case result(String)
        case failed(String)
    }

    enum Action: Equatable {
        case back, setUpLater, advance, finish
        case permission(Permission, PermissionAction)
        case startPractice, stopPractice, discardPractice
    }

    struct Control {
        let title: String
        let action: Action
        var prominent = false
        var enabled = true
        var shortcut: KeyboardShortcut?

        func activate(_ onAction: (Action) -> Void) {
            if enabled { onAction(action) }
        }
    }

    let step: Step
    let onAction: (Action) -> Void

    private typealias Space = FloweyDesign.Space

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.related) {
                Image(systemName: "waveform").accessibilityHidden(true)
                Text("Flowy").font(FloweyDesign.TypeStyle.heading)
                Spacer(minLength: Space.inset)
                Text("Step \(step.position) of 4 · \(step.name)")
                    .font(FloweyDesign.TypeStyle.compact)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Space.section)
            .padding(.vertical, Space.inset)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.inset) {
                    content
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, Space.section)
                .padding(.vertical, Space.inset)
                .frame(maxWidth: .infinity)
            }
            .id(step.position)
            Divider()
            footer
                .padding(.horizontal, Space.section)
                .padding(.vertical, Space.inset)
        }
        .background(FloweyDesign.canvas)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            heading("Welcome to Flowy", "Turn your voice into text on this Mac. No account required.")
            detail("Choose what to allow", "Check access for your speech engine. Accessibility is optional.")
            detail("Try your shortcut", "Practice without typing into another app, changing the clipboard or saving to history.")
            detail("Come back anytime", "Choose Permissions & Setup from the Flowy microphone menu in the menu bar.")
        case let .access(backend, permissions, _, _):
            heading("Check access", "For \(backend). Return here after changing System Settings.")
            VStack(alignment: .leading, spacing: Space.related) {
                ForEach(permissions) { permission in
                    if permission.id != permissions.first?.id { Divider() }
                    permissionRow(permission)
                }
            }
        case let .practice(shortcut, preview):
            heading("Try it here", "Practice is optional. Nothing is pasted, copied or saved to history. Leaving this step clears the preview.")
            shortcutDetail(shortcut)
            Text("Keep this window active. Recording elsewhere is ordinary dictation.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            practiceControls(preview)
            GroupBox {
                VStack(alignment: .leading, spacing: Space.related) {
                    FloweyDesign.SectionHeading(title: "Temporary preview")
                    practiceStatus(preview)
                }
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                .padding(Space.tight)
            }
        case let .finish(shortcut, delivery):
            heading("Dictate in another app", "Place the cursor in a text field where you want to write.")
            shortcutDetail(shortcut)
            detail("Where your words go", delivery)
            detail("Find Flowy in the menu bar", "Click the microphone for Settings or Permissions & Setup. Flowy has no Dock icon.")
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.related) {
                later
                Spacer(minLength: Space.related)
                back
                primary
            }
            VStack(alignment: .trailing, spacing: Space.related) {
                primary
                HStack(spacing: Space.related) {
                    later
                    Spacer(minLength: Space.related)
                    back
                }
            }
        }
    }

    private var later: some View {
        button(laterControl)
    }

    @ViewBuilder
    private var back: some View {
        if let backControl { button(backControl) }
    }

    private var primary: some View { button(primaryControl) }

    var laterControl: Control {
        Control(title: "Set Up Later", action: .setUpLater, shortcut: .cancelAction)
    }

    var backControl: Control? {
        step.position > 1 ? Control(title: "Back", action: .back) : nil
    }

    var primaryControl: Control {
        switch step {
        case .welcome:
            return Control(title: "Get Started", action: .advance, prominent: true, shortcut: .defaultAction)
        case let .access(_, _, canContinue, clipboardOnly):
            return Control(title: clipboardOnly ? "Continue with Clipboard" : "Continue", action: .advance,
                           prominent: true, enabled: canContinue, shortcut: .defaultAction)
        case let .practice(_, preview):
            switch preview {
            case .result:
                return Control(title: "Continue", action: .advance, prominent: true, shortcut: .defaultAction)
            case .starting, .listening, .transcribing:
                return Control(title: "Skip Practice", action: .advance, enabled: false)
            case .ready, .waiting, .failed:
                return Control(title: "Skip Practice", action: .advance)
            }
        case .finish:
            return Control(title: "Finish & Open Settings", action: .finish, prominent: true, shortcut: .defaultAction)
        }
    }

    private func button(_ control: Control) -> some View {
        FloweyDesign.Action(title: "\(control.title)", prominent: control.prominent) {
            control.activate(onAction)
        }
        .fixedSize()
        .disabled(!control.enabled)
        .keyboardShortcut(control.shortcut)
    }

    private func heading(_ title: LocalizedStringKey, _ description: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(title).font(FloweyDesign.TypeStyle.title).accessibilityAddTraits(.isHeader)
            Text(description).font(FloweyDesign.TypeStyle.body).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ title: LocalizedStringKey, _ description: String) -> some View {
        FloweyDesign.SectionHeading(title: title, detail: "\(description)")
    }

    private func shortcutDetail(_ shortcut: Shortcut) -> some View {
        switch shortcut {
        case let .available(instructions):
            return detail("Your shortcut", instructions)
        case .unavailable:
            return detail("Shortcut unavailable", "Choose another shortcut in Flowy Settings → Record.")
        }
    }

    private func permissionRow(_ permission: PermissionRow) -> some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.related) {
                    permissionTitle(permission)
                    Spacer(minLength: Space.related)
                    permissionStatus(permission.status)
                }
                VStack(alignment: .leading, spacing: Space.tight) {
                    permissionTitle(permission)
                    permissionStatus(permission.status)
                }
            }
            HStack(alignment: .top, spacing: Space.related) {
                Text(permission.explanation).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let control = permission.control {
                    button(control)
                        .accessibilityLabel(control.action == .permission(permission.id, .request)
                            ? "Allow \(permission.id.rawValue)" : "Open \(permission.id.rawValue) Settings")
                }
            }
            if let recovery = permission.recovery { Text(recovery) }
        }
        .font(FloweyDesign.TypeStyle.detail)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func permissionTitle(_ permission: PermissionRow) -> some View {
        Text(permission.id.rawValue).font(FloweyDesign.TypeStyle.heading)
    }

    private func permissionStatus(_ status: PermissionStatus) -> some View {
        let warning = status == .denied || status == .restricted
        return FloweyDesign.StatusLabel(
            title: "\(status.rawValue)",
            symbol: warning ? "exclamationmark.triangle" : (status == .allowed ? "checkmark.circle" : "circle"),
            tone: warning ? .warning : (status == .allowed ? .success : .neutral)
        )
    }

    @ViewBuilder
    private func practiceControls(_ preview: PracticePreview) -> some View {
        HStack(spacing: Space.related) {
            ForEach(controls(for: preview), id: \.title) { button($0) }
        }
    }

    func controls(for preview: PracticePreview) -> [Control] {
        let discard = Control(title: "Discard", action: .discardPractice)
        switch preview {
        case .ready:
            return [Control(title: "Start Practice", action: .startPractice, prominent: true, shortcut: .defaultAction)]
        case .listening:
            return [Control(title: "Stop Practice", action: .stopPractice, prominent: true, shortcut: .defaultAction), discard]
        case .starting, .transcribing:
            return [discard]
        case .waiting:
            return [Control(title: "Start Practice", action: .startPractice, enabled: false)]
        case .failed:
            return [Control(title: "Try Again", action: .startPractice, prominent: true, shortcut: .defaultAction), discard]
        case .result:
            return [Control(title: "Try Again", action: .startPractice), discard]
        }
    }

    @ViewBuilder
    private func practiceStatus(_ preview: PracticePreview) -> some View {
        switch preview {
        case .ready:
            Text("Try saying “Let’s meet tomorrow at noon.”").foregroundStyle(.secondary)
        case .starting:
            FloweyDesign.SessionPill(status: .starting)
        case .listening:
            FloweyDesign.SessionPill(status: .listening)
        case .transcribing:
            FloweyDesign.SessionPill(status: .processing)
        case .waiting:
            Text("Waiting for the current recording to finish…").foregroundStyle(.secondary)
        case let .result(transcript):
            Text(transcript).font(FloweyDesign.TypeStyle.heading)
                .fixedSize(horizontal: false, vertical: true)
        case let .failed(message):
            FloweyDesign.StatusLabel(title: "\(message)", symbol: "exclamationmark.triangle", tone: .warning)
            Text("Go Back to check access, or change language or engine in Settings → Record.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
