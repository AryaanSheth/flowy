import SwiftUI

struct ValueMenu<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    let value: String
    var showsTitle = true
    @ViewBuilder let options: () -> Options
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    var body: some View {
        let ink = FloweyDesign.Instrument(scheme: scheme, contrast: contrast)
        HStack(spacing: 10) {
            if showsTitle {
                Text(title).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            Menu {
                Picker(title, selection: $selection, content: options)
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: value).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovered ? ink.signal : ink.caption)
                .padding(.horizontal, 8)
                .frame(minHeight: 30)
                .background(hovered ? ink.signal.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hovered = $0 }
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .help(value)
        }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case dictation = "Dictation", dictionary = "Dictionary", history = "History"
    case ai = "AI", system = "Settings"

    enum Group: String, CaseIterable, Identifiable {
        case dictation = "Dictation", library = "Library", ai = "AI", settings = "Settings"
        var id: Self { self }
        var firstPage: SettingsPage {
            switch self {
            case .dictation: return .dictation
            case .library: return .history
            case .ai: return .ai
            case .settings: return .system
            }
        }
        var symbol: String {
            switch self {
            case .dictation: return "waveform"
            case .library: return "books.vertical"
            case .ai: return "sparkles"
            case .settings: return "gearshape"
            }
        }
    }

    var id: Self { self }
    var group: Group {
        switch self {
        case .dictation: return .dictation
        case .dictionary, .history: return .library
        case .ai: return .ai
        case .system: return .settings
        }
    }
}

struct SettingsNavigation: View {
    @Binding var selection: SettingsPage
    var rail = false
    var signal = Color.accentColor
    static let railWidth: CGFloat = 156

    var group: Binding<SettingsPage.Group> {
        Binding(get: { selection.group }, set: { if $0 != selection.group { selection = $0.firstPage } })
    }

    var body: some View {
        if rail {
            VStack(spacing: 5) {
                destinations
                Spacer(minLength: 0)
            }
                .padding(.vertical, 16)
                .frame(width: Self.railWidth)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preferences page")
                .accessibilityValue(selection.rawValue)
        } else {
            HStack(spacing: 0) {
                destinations
            }
            .padding(.horizontal, FloweyDesign.Space.inset)
            .padding(.vertical, FloweyDesign.Space.related)
        }
    }

    private var destinations: some View {
        ForEach(SettingsPage.Group.allCases) { section in
            let selected = selection.group == section
            Button { group.wrappedValue = section } label: {
                HStack(spacing: 10) {
                    if rail { Image(systemName: section.symbol).frame(width: 18).accessibilityHidden(true) }
                    Text(section.rawValue)
                }
                .font(.system(size: rail ? 14 : 13, weight: selected ? .semibold : .regular))
                .padding(.horizontal, rail ? 10 : 3)
                .frame(maxWidth: .infinity, minHeight: rail ? 36 : 30, alignment: rail ? .leading : .center)
                .foregroundStyle(selected ? signal : Color.primary.opacity(0.8))
                .background(selected ? signal.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, rail ? 10 : 0)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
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
                Text("Shortcut")
                Spacer()
                Button("Reset") { keys = "Alt+Space" }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Reset Shortcut")
                    .help("Reset to Option + Space")
                HotkeyRecorderView(hotkey: $keys)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 30)
                    .padding(.horizontal, 12)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
            HStack {
                Text("Behavior")
                Spacer()
                HStack(spacing: 2) {
                    ForEach(HotkeyMode.allCases) { option in
                        Button { mode = option } label: {
                            Text(option.title)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 62, height: 26)
                                .foregroundStyle(mode == option ? Color.primary : .secondary)
                                .background(mode == option ? Color.primary.opacity(0.13) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(mode == option ? .isSelected : [])
                        .help(option.subtitle)
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
            if effective != RegisteredShortcut(keys: keys, mode: mode) {
                Text(summary)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(FloweyDesign.Space.inset)
    }
}

struct SettingsCaptureOptions: View {
    @Binding var draft: AppConfig

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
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
