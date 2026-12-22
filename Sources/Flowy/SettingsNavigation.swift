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
    case record = "Record", dictionary = "Dictionary", history = "History"
    case capture = "Capture", ai = "Local AI", system = "System"

    enum Group: String, CaseIterable, Identifiable {
        case daily = "Daily", advanced = "Advanced"
        var id: Self { self }
        var firstPage: SettingsPage { self == .daily ? .record : .capture }
    }

    var id: Self { self }
    var symbol: String {
        switch self {
        case .record: return "mic"
        case .dictionary: return "book"
        case .history: return "clock"
        case .capture: return "waveform"
        case .ai: return "cpu"
        case .system: return "gearshape"
        }
    }

    var group: Group {
        switch self {
        case .record, .dictionary, .history: return .daily
        case .capture, .ai, .system: return .advanced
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
            destinations
                .frame(width: Self.railWidth)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preferences page")
                .accessibilityValue("\(selection.group.rawValue), \(selection.rawValue)")
        } else {
            HStack(spacing: 0) {
                ForEach(SettingsPage.allCases) { page in
                    let selected = page == selection
                    Button { selection = page } label: {
                        Image(systemName: page.symbol)
                            .font(.system(size: 15, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? signal : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(selected ? signal.opacity(0.10) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.rawValue)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(page.rawValue)
                }
            }
            .padding(.horizontal, FloweyDesign.Space.inset)
            .padding(.vertical, FloweyDesign.Space.related)
        }
    }

    private var destinations: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
                ForEach(SettingsPage.Group.allCases) { section in
                    VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                        Text(section.rawValue)
                            .font(FloweyDesign.TypeStyle.compact)
                            .foregroundStyle(.secondary)
                            .padding(.leading, FloweyDesign.Space.related)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(SettingsPage.allCases.filter { $0.group == section }) { page in
                            let selected = page == selection
                            Button { selection = page } label: {
                                HStack(spacing: FloweyDesign.Space.related) {
                                    Image(systemName: page.symbol).frame(width: 18).accessibilityHidden(true)
                                    Text(page.rawValue)
                                }
                                .font(FloweyDesign.Instrument.text.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, FloweyDesign.Space.related)
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                                .foregroundStyle(selected ? signal : Color.primary)
                                .background(selected ? signal.opacity(0.12) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(.horizontal, FloweyDesign.Space.related)
            .padding(.vertical, FloweyDesign.Space.inset)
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
