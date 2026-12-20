import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case record = "Record", dictionary = "Dictionary", history = "History"
    case capture = "Capture", ai = "Local AI", system = "System"

    enum Group: String, CaseIterable, Identifiable {
        case daily = "Daily", advanced = "Advanced"
        var id: Self { self }
        var firstPage: SettingsPage { self == .daily ? .record : .capture }
    }

    var id: Self { self }
    var group: Group {
        switch self {
        case .record, .dictionary, .history: return .daily
        case .capture, .ai, .system: return .advanced
        }
    }
}

struct SettingsNavigation: View {
    @Binding var selection: SettingsPage

    var group: Binding<SettingsPage.Group> {
        Binding(get: { selection.group }, set: { if $0 != selection.group { selection = $0.firstPage } })
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: FloweyDesign.Space.section) { groupPicker; pagePicker }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) { groupPicker; pagePicker }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, FloweyDesign.Space.section)
        .padding(.vertical, FloweyDesign.Space.inset)
    }

    private var groupPicker: some View {
        Picker("Preferences group", selection: group) {
            ForEach(SettingsPage.Group.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var pagePicker: some View {
        Picker("Preferences page", selection: $selection) {
            ForEach(SettingsPage.allCases.filter { $0.group == selection.group }) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

struct SettingsShortcutEditor: View {
    @Binding var keys: String
    @Binding var mode: HotkeyMode
    let effective: RegisteredShortcut?

    var summary: String {
        guard let effective else { return "No shortcut is registered. Use Start Recording or choose another shortcut." }
        if effective != RegisteredShortcut(keys: keys, mode: mode) {
            return "Still registered: \(effective.keys) (\(effective.mode.title)). \(effective.instructions)"
        }
        return "Registered: \(effective.keys) (\(effective.mode.title)). \(effective.instructions)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
            HStack {
                Text("Recording shortcut").font(.headline)
                Spacer()
                Button("Reset Shortcut") { keys = "Alt+Space" }
                    .help("Reset to Option + Space")
            }
            HotkeyRecorderView(hotkey: $keys).frame(height: 30)
            Picker("Shortcut behavior", selection: $mode) {
                ForEach(HotkeyMode.allCases) { Text($0.title).tag($0) }
            }
            Text(summary)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(FloweyDesign.Space.inset)
    }
}

struct SettingsCaptureOptions: View {
    @Binding var draft: AppConfig

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
            Stepper("Maximum duration: \(draft.maxRecordingSecs) s",
                    value: $draft.maxRecordingSecs, in: 5...300, step: 5)
            Toggle("Auto-stop on silence", isOn: $draft.vadEnabled)
            if draft.vadEnabled {
                Stepper("Silence delay: \(draft.vadSilenceSeconds, specifier: "%.1f") s",
                        value: $draft.vadSilenceSeconds, in: 0.5...5.0, step: 0.1)
            }
            VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                Toggle("Live text streaming", isOn: $draft.liveStreamingEnabled)
                Text("In supported fields, Apple recognition can insert partial words while you speak.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Sound feedback", isOn: $draft.feedbackSoundsEnabled)
            Toggle("Menu bar active label", isOn: $draft.activeMenuBarLabelEnabled)
        }
        .padding(FloweyDesign.Space.inset)
    }
}
