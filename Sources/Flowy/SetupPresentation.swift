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
    var contrastOverride: ColorSchemeContrast? = nil
    var microphoneCheck: String? = nil

    private typealias Space = FloweyDesign.Space
    private typealias Instrument = FloweyDesign.Instrument
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var ink: Instrument { Instrument(scheme: scheme, contrast: contrastOverride ?? contrast) }
    private var rule: some View { Rectangle().fill(ink.rule).frame(height: 1) }

    var body: some View {
        if case .welcome = step {
            welcome
                .environment(\.colorScheme, .dark)
        } else {
            guidedSteps
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            FloweyDesign.TidalWave()
                .frame(minHeight: 120, maxHeight: 280)
            Text("Welcome to Flowy")
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(.white)
                .tracking(-1)
                .accessibilityAddTraits(.isHeader)
            Text("Speak naturally. Flowy turns your words\ninto text on your Mac.")
                .font(.system(size: 17))
                .foregroundStyle(Instrument(scheme: .dark, contrast: contrastOverride ?? contrast).caption)
                .lineSpacing(3)
                .padding(.top, 14)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                primaryControl.activate(onAction)
            } label: {
                HStack(spacing: 12) {
                    Text(primaryControl.title)
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.black)
                .frame(width: 204, height: 46)
                .background(Instrument.turquoise, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 32)
            Button(laterControl.title) { laterControl.activate(onAction) }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .padding(.vertical, 16)
            Spacer(minLength: 20)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Instrument(scheme: .dark, contrast: contrastOverride ?? contrast).paper)
        .clipped()
    }

    private var guidedSteps: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.related) {
                FloweyDesign.Wave(level: 0.95)
                    .stroke(ink.signal, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .frame(width: 30, height: 18)
                    .accessibilityHidden(true)
                Text("Flowy").font(FloweyDesign.TypeStyle.heading)
                Spacer(minLength: Space.inset)
                Text("Step \(step.position) of 4 · \(step.name)")
                    .font(FloweyDesign.TypeStyle.compact)
                    .foregroundStyle(ink.caption)
                HStack(spacing: Space.tight) {
                    ForEach(1...4, id: \.self) { index in
                        ink.cell(activeFill: index == step.position ? ink.signal : nil)
                            .frame(width: 12, height: 3)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, Space.section)
            .padding(.vertical, Space.inset)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, Space.section)
                .padding(.vertical, Space.inset)
                .frame(maxWidth: .infinity)
            }
            .id(step.position)
            rule
            footer
                .padding(.horizontal, Space.section)
                .padding(.vertical, Space.inset)
        }
        .background(ink.paper)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            EmptyView()
        case let .access(backend, permissions, _, _):
            heading("Check access", "For \(backend). Return here after changing System Settings.")
            VStack(alignment: .leading, spacing: Space.related) {
                ForEach(permissions) { permission in
                    if permission.id != permissions.first?.id { rule }
                    permissionRow(permission)
                }
            }
        case let .practice(shortcut, preview):
            VStack(alignment: .leading, spacing: Space.inset) {
                Label("Temporary preview", systemImage: "lock")
                    .font(Instrument.label).foregroundStyle(ink.caption)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: Space.tight) {
                    practiceStatus(preview)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                rule
                practiceControls(preview)
                if let microphoneCheck {
                    Label(microphoneCheck, systemImage: "mic")
                        .font(.callout)
                        .foregroundStyle(ink.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Microphone check: \(microphoneCheck)")
                }
            }
            shortcutDetail(shortcut)
            Text("Keep this window active. Recording elsewhere is ordinary dictation.")
                .font(Instrument.text).fixedSize(horizontal: false, vertical: true)
            Text("Practice is optional. Nothing is pasted, copied or saved to history. Leaving this step clears the preview.")
                .foregroundStyle(ink.caption).fixedSize(horizontal: false, vertical: true)
        case let .finish(shortcut, delivery):
            heading("Dictate in another app", "Place the cursor in a text field where you want to write.")
            rule
            shortcutDetail(shortcut)
            detail("Delivery", delivery)
            rule
            detail("Menu bar", "Click the microphone for Settings or Permissions & Setup. Flowy has no Dock icon.")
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
        .tint(control.prominent ? Instrument.action : nil)
    }

    private func heading(_ title: LocalizedStringKey, _ description: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(title).font(FloweyDesign.TypeStyle.title).accessibilityAddTraits(.isHeader)
            Text(description).font(Instrument.text).foregroundStyle(ink.caption)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ title: LocalizedStringKey, _ description: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.inset) {
            Text(title).font(Instrument.label).foregroundStyle(ink.caption)
                .frame(width: 96, alignment: .leading).accessibilityAddTraits(.isHeader)
            Text(description).font(Instrument.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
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
                Text(permission.explanation).foregroundStyle(ink.caption)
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
        let symbol = warning ? "exclamationmark.triangle" : (status == .allowed ? "checkmark.circle" : "circle")
        return Label(status.rawValue, systemImage: symbol)
            .font(Instrument.label)
            .foregroundStyle(warning ? ink.warning : status == .allowed ? ink.signal : ink.caption)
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
            Text("Try saying “Let’s meet tomorrow at noon.”").font(Instrument.readout)
        case .starting:
            readout(.starting)
        case .listening:
            readout(.listening)
        case .transcribing:
            readout(.processing)
        case .waiting:
            Text("Waiting for the current recording to finish…").foregroundStyle(ink.caption)
        case let .result(transcript):
            Text(transcript).font(Instrument.readout)
                .fixedSize(horizontal: false, vertical: true)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(FloweyDesign.TypeStyle.heading).foregroundStyle(ink.warning)
                .fixedSize(horizontal: false, vertical: true)
            Text("Go Back to check access, or change language or engine in Settings → Record.")
                .foregroundStyle(ink.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func readout(_ status: FloweyDesign.SessionStatus) -> some View {
        Label {
            Text(status.label)
        } icon: {
            if status == .listening && !reduceMotion {
                FloweyDesign.Wave(level: 0.65)
                    .stroke(ink.signal, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 24, height: 10)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: status == .listening ? "mic.fill" : status.symbol)
            }
        }
            .font(Instrument.readout)
            .foregroundStyle(status == .listening ? ink.signal : Color.primary)
    }
}
