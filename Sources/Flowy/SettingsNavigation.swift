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
    static let railWidth: CGFloat = 172
    @State private var hovered: SettingsPage.Group?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var group: Binding<SettingsPage.Group> {
        Binding(get: { selection.group }, set: { if $0 != selection.group { selection = $0.firstPage } })
    }

    var body: some View {
        if rail {
            VStack(alignment: .leading, spacing: 4) {
                Text("Flowy")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .tracking(-0.6)
                    .padding(.leading, 23)
                    .padding(.bottom, 17)
                destinations
                Spacer(minLength: 0)
            }
                .padding(.top, 38)
                .padding(.bottom, 12)
                .frame(width: Self.railWidth)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preferences page")
                .accessibilityValue(selection.rawValue)
        } else {
            HStack(spacing: 3) {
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
                    if rail {
                        Image(systemName: section.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(selected ? signal : Color.secondary)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                    }
                    Text(section.rawValue)
                }
                .font(.system(size: rail ? 14 : 13, weight: selected ? .semibold : .medium))
                .padding(.horizontal, rail ? 12 : 3)
                .frame(maxWidth: .infinity, minHeight: rail ? 38 : 32, alignment: rail ? .leading : .center)
                .foregroundStyle(selected && !rail ? signal : Color.primary.opacity(selected ? 1 : 0.86))
                .background {
                    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    if selected {
                        shape.fill(LinearGradient(colors: [signal.opacity(0.15), signal.opacity(0.075)],
                                                  startPoint: .leading, endPoint: .trailing))
                        shape.strokeBorder(signal.opacity(contrast == .increased ? 1 : 0.13))
                    } else if hovered == section {
                        shape.fill(Color.primary.opacity(0.055))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { hovered = section } else if hovered == section { hovered = nil }
            }
            .animation(reducedMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .padding(.horizontal, rail ? 12 : 0)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

}

struct SettingsShortcutEditor: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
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
        let ink = FloweyDesign.Instrument(scheme: scheme, contrast: contrast)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Shortcut", systemImage: "command")
                    .labelStyle(PreferenceLabel())
                Spacer()
                if keys != "Alt+Space" {
                    Button { keys = "Alt+Space" } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Reset Shortcut")
                    .help("Reset to Option + Space")
                }
                HotkeyRecorderView(hotkey: $keys)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 30)
                    .padding(.horizontal, 12)
                    .background(LinearGradient(colors: [.primary.opacity(0.11), .primary.opacity(0.055)],
                                               startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(ink.rule, lineWidth: 0.7).allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 2)
            }
            Divider()
            HStack {
                Label("Activation", systemImage: "hand.tap")
                    .labelStyle(PreferenceLabel())
                Spacer()
                HStack(spacing: 2) {
                    ForEach(HotkeyMode.allCases) { option in
                        Button { mode = option } label: {
                            Text(option.title)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 62, height: 26)
                                .foregroundStyle(mode == option ? ink.signal : ink.caption)
                                .background(mode == option ? ink.signal.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(mode == option ? .isSelected : [])
                        .help(option.subtitle)
                    }
                }
                .padding(3)
                .background(Color.black.opacity(scheme == .dark ? 0.23 : 0.05), in: RoundedRectangle(cornerRadius: 8))
            }
            if effective != RegisteredShortcut(keys: keys, mode: mode) {
                Text(summary)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct PreferenceLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon.font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 18)
            configuration.title.font(.system(size: 14, weight: .medium))
        }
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
