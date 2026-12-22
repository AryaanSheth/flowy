import AppKit
import Speech
import SwiftUI

private enum G {
    static let text    = Color.primary
    static let dim     = Color.secondary
    static let faint   = Color.primary.opacity(0.76)
    static let border  = Color(nsColor: .separatorColor)
    static let fill    = Color.primary.opacity(0.055)
    static let teal = FloweyDesign.Instrument.turquoise
    static let danger  = Color(nsColor: .systemRed)
    static let warn    = Color(nsColor: .systemOrange)
}

private struct NudgeBtn: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(configuration.isPressed ? G.teal.opacity(0.6) : G.faint)
    }
}

private struct GlassField: TextFieldStyle {
    // swiftlint:disable:next identifier_name
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(G.text)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(G.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(G.border, lineWidth: 1))
    }
}

private struct Divider: View {
    var body: some View { G.border.frame(height: 1) }
}

// MARK: – Main view
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var shortcut: RegisteredShortcutState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: FloweyDesign.Instrument { .init(scheme: scheme, contrast: contrast) }

    @StateObject private var workspace: SettingsWorkspace
    private var draft: AppConfig {
        get { workspace.draft }
        nonmutating set { workspace.draft = newValue }
    }
    @ObservedObject var location: SettingsLocation
    private var tab: SettingsPage { location.page }
    @State private var devices: [AudioInputDevice] = []
    @State private var testInput = ""
    @State private var bundleID = ""
    @State private var ruleMode: DictationMode = .message
    @State private var historyQuery = ""
    @State private var reprocessMode: DictationMode = .message
    @State private var reprocessed: (id: UUID, text: String)?
    @State private var pendingHistoryDeletion: HistoryDeletion?
    @State private var backupMessage = ""
    @State private var autosaveTask: Task<Void, Never>? = nil
    @StateObject private var ollamaManager = OllamaManager()

    init(model: AppModel, shortcut: RegisteredShortcutState, location: SettingsLocation) {
        self.location = location
        self.model = model
        self.shortcut = shortcut
        _workspace = StateObject(wrappedValue: SettingsWorkspace(current: { model.config }, persist: {
            try model.saveConfig($0)
            return model.config
        }))
    }

    var body: some View {
        ZStack {
            ink.paper.ignoresSafeArea()

            VStack(spacing: 0) {
                workspaceContent
                if !workspace.message.isEmpty || model.lastError != nil { footer }
            }
        }
        .onAppear {
            refreshDevices()
            model.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.flushSettings)) { _ in
            autosaveTask?.cancel()
            workspace.flush()
        }
        .onChange(of: draft) { _ in scheduleAutosave() }
    }

    private var workspaceContent: some View {
        GeometryReader { proxy in
            let rail = proxy.size.width >= 440 + SettingsNavigation.railWidth
            let layout = rail ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                SettingsNavigation(selection: $location.page, rail: rail, signal: ink.signal)
                    .frame(maxWidth: rail ? nil : .infinity)
                    .padding(.top, rail ? 0 : 25)
                    .background {
                        LinearGradient(colors: [ink.signal.opacity(rail ? 0.035 : 0), Color.clear],
                                       startPoint: .topLeading, endPoint: .bottom)
                            .background(Color.black.opacity(scheme == .dark ? 0.26 : 0.025))
                            .ignoresSafeArea()
                    }
                    .overlay(alignment: rail ? .trailing : .bottom) {
                        ink.rule.opacity(contrast == .increased ? 1 : 0.35)
                            .frame(width: rail ? 1 : nil, height: rail ? nil : 1)
                    }
                settingsContent(rail: rail)
            }
        }
    }

    // MARK: – Content
    private func settingsContent(rail: Bool) -> some View {
        ScrollView {
            Group {
                switch tab {
                case .dictation: dictationTab
                case .dictionary, .history: libraryTab
                case .ai:         aiTab
                case .system:     systemTab
                }
            }
            .id(tab)
            .frame(maxWidth: 660, alignment: .topLeading)
            .padding(.horizontal, rail ? 30 : 22)
            .padding(.top, rail ? 34 : 22)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    // MARK: – Footer
    private var footer: some View {
        HStack(spacing: 6) {
            if let error = workspace.message.isEmpty ? model.lastError : workspace.message {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(G.danger)
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(G.danger)
                    .fixedSize(horizontal: false, vertical: true)
                if !workspace.message.isEmpty {
                    if workspace.hasPendingPreferences {
                        Button("Retry preferences") { workspace.flush() }
                    }
                    Button("Discard & Reload") { workspace.discardAndReload() }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(G.fill)
        .overlay(alignment: .top) { G.border.frame(height: 1) }
    }

    // MARK: – Tabs

    private var dictationTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabTitle("Dictation")
            if model.permissions.recordingBlock(for: model.config.recognitionBackend) != nil {
                HStack {
                    Label(permissionSummary, systemImage: "exclamationmark.circle").foregroundStyle(ink.warning)
                    Spacer()
                    setupButton.buttonStyle(.plain).foregroundStyle(ink.signal)
                }
                .font(.callout)
                .padding(.bottom, 14)
            }
            settingsSection {
                SettingsShortcutEditor(keys: $workspace.draft.hotkey, mode: $workspace.draft.hotkeyMode,
                                       effective: shortcut.effective)
            }
            .padding(.bottom, 16)
            settingsSection {
                row("Delivery", symbol: "text.cursor") {
                    ValueMenu(title: "Delivery", selection: outputModeBinding, value: draft.outputMode.title, showsTitle: false) {
                        ForEach(OutputMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
                if model.config.outputMode != .clipboard && !model.permissions.accessibilityTrusted {
                    Text("Clipboard only until Accessibility is enabled.")
                        .font(.callout).foregroundStyle(ink.caption)
                        .padding(.leading, 44).padding(.trailing, 14).padding(.bottom, 10)
                }

                Divider().padding(.horizontal, 14)

                row("Language", symbol: "globe") {
                    ValueMenu(title: "Language", selection: recognitionLocaleBinding,
                              value: draft.recognitionLocaleIdentifier.map { Self.localeDisplayName(Locale(identifier: $0)) } ?? "System",
                              showsTitle: false) {
                        Text("System").tag("")
                        ForEach(Self.supportedSpeechLocales, id: \.identifier) { locale in
                            Text(Self.localeDisplayName(locale)).tag(locale.identifier)
                        }
                    }
                }

                Divider().padding(.horizontal, 14)

                row("Engine", symbol: "cpu") {
                    ValueMenu(title: "Engine", selection: $workspace.draft.recognitionBackend,
                              value: draft.recognitionBackend.title, showsTitle: false) {
                        ForEach(RecognitionBackend.allCases) { backend in
                            Text(backend.title).tag(backend)
                        }
                    }
                }

                if draft.recognitionBackend == .whisper {
                    Text("Whisper downloads the selected model on first use and transcribes locally after you stop.")
                        .font(.system(size: 10))
                        .foregroundStyle(G.faint)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }

                Divider().padding(.horizontal, 14)

                // Input device
                row("Microphone", symbol: "mic") {
                    HStack(spacing: 8) {
                        Button { refreshDevices() } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12))
                        }
                        .accessibilityLabel("Refresh microphones")
                        .buttonStyle(.plain)
                        ValueMenu(title: "Microphone", selection: inputDeviceBinding,
                                  value: draft.inputDevice.map { uid in devices.first { $0.uid == uid }?.name ?? "Unavailable" } ?? "System default",
                                  showsTitle: false) {
                            Text("System default").tag("")
                            ForEach(devices) { d in Text(d.name).tag(d.uid) }
                        }
                    }
                }
            }
            DisclosureGroup("Modes and app rules") {
                ModeSettingsControls(draft: Binding(get: { draft }, set: { next in
                    let typing = next.customInstruction != draft.customInstruction
                    draft = next
                    if !typing { workspace.flush() }
                }), bundleID: $bundleID, ruleMode: $ruleMode)
                .padding(.top, 8)
            }
            .padding(.top, 16)
            DisclosureGroup("Capture options") {
                SettingsCaptureOptions(draft: $workspace.draft)
            }
            .padding(.top, 16)
        }
    }

    private var statsSummary: some View {
        settingsSection {
            HStack(spacing: 0) {
                statCell("Words", formatCount(model.stats.totalWords))
                statDivider
                statCell("Avg", model.stats.overallWPM > 0 ? "\(model.stats.overallWPM) WPM" : "—")
                statDivider
                statCell("Time", formatDuration(model.stats.totalDurationSeconds))
                statDivider
                if model.status == .recording {
                    statCell("Now", model.liveWPM > 0 ? "\(model.liveWPM) WPM" : "—")
                } else {
                    statCell("Last", model.stats.lastWPM > 0 ? "\(model.stats.lastWPM) WPM" : "—")
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var libraryTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Library").font(.system(size: 25, weight: .semibold)).tracking(-0.65).accessibilityAddTraits(.isHeader)
                Spacer()
                HStack(spacing: 2) {
                    ForEach([SettingsPage.history, .dictionary]) { page in
                        Button { location.page = page } label: {
                            Text(page.rawValue)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(tab == page ? ink.signal : ink.caption)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background(tab == page ? ink.signal.opacity(0.09) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(tab == page ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(G.fill, in: RoundedRectangle(cornerRadius: 10))
            }
            if tab == .history { historyTab } else { dictionaryTab }
        }
    }

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsLanguageControls(workspace: workspace)
            libraryField("Preview a spoken phrase", symbol: "text.bubble", text: $testInput)
            if !testInput.isEmpty {
                Text(SpokenPhrases(dictionary: draft.dictionary, snippets: draft.snippets).expand(testInput).text)
                    .textSelection(.enabled)
            }
        }
    }

    private func libraryField(_ label: String, symbol: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(ink.caption).accessibilityHidden(true)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(ink.caption)
                }
                .accessibilityLabel("Clear text")
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 40)
        .background(G.fill, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(ink.rule.opacity(0.55)).allowsHitTesting(false) }
    }

    private enum HistoryDeletion: Identifiable {
        case entry(UUID), all

        var id: String {
            switch self {
            case .entry(let id): return id.uuidString
            case .all: return "all"
            }
        }
    }

    private var historyTab: some View {
        let matches = TranscriptHistory.matching(model.history, query: historyQuery)
        return VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
            if let historyError = model.historyError {
                Text(historyError).foregroundStyle(ink.warning)
            }
            if let result = model.lastTranscript {
                LatestTranscriptRecovery(result: result)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(G.fill, in: RoundedRectangle(cornerRadius: 12))
            }
            libraryField("Search transcripts", symbol: "magnifyingglass", text: $historyQuery)
            DisclosureGroup("History options") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Save transcripts", isOn: $workspace.draft.saveTranscriptHistory)
                    Text("Text only. Preserved entries stay until deleted. Each save keeps the newest \(model.config.historySize) new entries. Turning saving off keeps existing entries.")
                        .font(.callout).foregroundStyle(ink.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    ValueMenu(title: "Reprocess mode", selection: $reprocessMode, value: reprocessMode.rawValue.capitalized) {
                        ForEach(DictationMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue.capitalized).tag(mode)
                        }
                    }
                    Text("Reprocessing edits text locally without audio, translation or AI.")
                        .font(.callout).foregroundStyle(ink.caption)
                    Button("Delete All…", role: .destructive) { pendingHistoryDeletion = .all }
                        .disabled(model.history.isEmpty && model.lastTranscript == nil)
                    statsSummary
                }
                .padding(.vertical, 10)
            }
            .font(.callout)
            .padding(.vertical, 4)
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.history.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(ink.signal)
                        .frame(width: 56, height: 56)
                        .background(ink.signal.opacity(0.07), in: Circle())
                        .accessibilityHidden(true)
                    Text(model.history.isEmpty ? "No saved transcripts" : "No matching transcripts")
                        .font(.system(size: 15, weight: .medium))
                    if !model.history.isEmpty {
                        Button("Clear search") { historyQuery = "" }.buttonStyle(.plain).foregroundStyle(ink.signal)
                    } else if !workspace.draft.saveTranscriptHistory {
                        Text("Saving is off in History options.").font(.callout).foregroundStyle(ink.caption)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(matches) { entry in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: entry.text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                        HStack(spacing: 16) {
                            Text(entry.isPreserved ? "Preserved" : "New")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            FloweyDesign.CopyAction(text: entry.text)
                            Button {
                                reprocessed = (entry.id, entry.reprocess(config: model.config, mode: reprocessMode))
                            } label: {
                                Label("Reprocess", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .help("Preview local edit")
                            Button { pendingHistoryDeletion = .entry(entry.id) } label: {
                                Label("Delete…", systemImage: "trash")
                            }
                            .help("Delete transcript…")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(ink.caption)
                        if let reprocessed, reprocessed.id == entry.id {
                            Divider()
                            Text("Local preview").font(.headline)
                            Text(verbatim: reprocessed.text).textSelection(.enabled)
                            FloweyDesign.CopyAction(text: reprocessed.text, title: "Copy Preview")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(G.fill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(ink.rule.opacity(0.36)).allowsHitTesting(false) }
                }
            }
        }
        .alert(item: $pendingHistoryDeletion) { deletion in
            Alert(
                title: Text("Delete saved transcript data?"),
                message: Text("This cannot be undone. Copies you made outside Flowy are not removed."),
                primaryButton: .destructive(Text("Delete")) {
                    switch deletion {
                    case .entry(let id):
                        model.deleteHistoryEntry(id)
                        if reprocessed?.id == id { reprocessed = nil }
                    case .all:
                        model.clearHistory()
                        reprocessed = nil
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var aiTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            tabTitle("AI")

            settingsSection {
                row("Local polish", symbol: "sparkles") {
                    Toggle("Local polish", isOn: $workspace.draft.ollamaEnabled).labelsHidden().tint(G.teal)
                }

                Text("Ollama edits on this Mac. If it fails, you keep the original.")
                    .font(.callout)
                    .foregroundStyle(G.faint)
                    .padding(.leading, 44).padding(.trailing, 14)
                    .padding(.bottom, 10)

                Divider().padding(.horizontal, 14)

                row("Ollama", symbol: "server.rack") {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(ollamaStatusColor)
                            .frame(width: 6, height: 6)
                        ProviderStatusControl(status: ollamaManager.installStatus) {
                            await ollamaManager.checkStatus(endpoint: draft.ollamaEndpoint, userInitiated: true)
                        }
                        ollamaStatusAction
                    }
                }

                if !ollamaManager.installMessage.isEmpty {
                    Text(ollamaManager.installMessage)
                        .font(.system(size: 10))
                        .foregroundStyle(G.warn)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }

                Divider().padding(.horizontal, 14)

                row("Model", symbol: "cube") {
                    ValueMenu(title: "Model", selection: $workspace.draft.ollamaModel,
                              value: draft.ollamaModel, showsTitle: false) {
                        Text(draft.ollamaModel).tag(draft.ollamaModel)
                        ForEach(ollamaManager.installedModels.filter { $0 != draft.ollamaModel }, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                }

                Divider().padding(.horizontal, 14)

                row("Tone", symbol: "textformat") {
                    ValueMenu(title: "Tone", selection: activeToneBinding,
                              value: (TonePreset.builtIns + draft.customTones).first { $0.id == draft.activeToneID }?.name ?? "Custom prompt",
                              showsTitle: false) {
                        Text("Custom prompt").tag("")
                        ForEach(TonePreset.builtIns) { tone in
                            Text(tone.name).tag(tone.id)
                        }
                        ForEach(draft.customTones) { tone in
                            Text(tone.name).tag(tone.id)
                        }
                    }
                }

                Divider().padding(.horizontal, 14)

                DisclosureGroup("Advanced") {
                    row("Endpoint") {
                        TextField("http://localhost:11434", text: $workspace.draft.ollamaEndpoint)
                            .textFieldStyle(GlassField())
                            .frame(width: 220)
                    }
                    Text("Custom prompt")
                        .font(.system(size: 13))
                        .foregroundStyle(G.text)
                    TextEditor(text: $workspace.draft.ollamaPrompt)
                        .font(.system(size: 11))
                        .foregroundStyle(G.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 88)
                        .padding(8)
                        .background(G.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(G.border, lineWidth: 1))
                    Text("Used when Tone is Custom prompt. Raw bypasses model polish.")
                        .font(.system(size: 10))
                        .foregroundStyle(G.faint)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
            }

            DisclosureGroup("Recommended models") {
                ForEach(OllamaManager.recommendedModels) { model in
                    recommendedModelRow(model)
                }
            }
        }
    }

    private var systemTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabTitle("Settings")
            HStack {
                Text(permissionSummary).foregroundStyle(ink.caption)
                Spacer()
                setupButton.buttonStyle(.plain).foregroundStyle(ink.signal)
            }
            .font(.callout)
            .padding(.bottom, 16)
            settingsSection {
                row("Launch at login", symbol: "power") {
                    Toggle("Launch at login", isOn: $workspace.draft.autostart).labelsHidden().tint(ink.signal)
                }

                Divider().padding(.horizontal, 14)

                row("Avoid password fields", symbol: "lock") {
                    Toggle("Avoid password fields", isOn: $workspace.draft.avoidSecureTextFields).labelsHidden().tint(ink.signal)
                }

                Divider().padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Disabled apps")
                        .font(.system(size: 13))
                        .foregroundStyle(G.text)
                    TextField("com.apple.Terminal, com.example.app", text: disabledAppsBinding)
                        .textFieldStyle(GlassField())
                }
                .padding(.vertical, 10).padding(.horizontal, 14)

                Divider().padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Clipboard-only apps")
                        .font(.system(size: 13))
                        .foregroundStyle(G.text)
                    TextField("com.apple.Terminal, com.example.app", text: clipboardOnlyAppsBinding)
                        .textFieldStyle(GlassField())
                }
                .padding(.vertical, 10).padding(.horizontal, 14)

                Divider().padding(.horizontal, 14)

                HStack(spacing: 8) {
                    Text(model.configPath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(G.faint)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        NSWorkspace.shared.selectFile(AppConfig.configURL.path, inFileViewerRootedAtPath: "")
                    } label: {
                        Image(systemName: "folder").font(.system(size: 11))
                    }.buttonStyle(NudgeBtn())
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Settings Backup").font(.headline)
                Text("Backups include preferences, vocabulary, and prompts, but no history or audio. Keep them private.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Export Saved Settings…") { exportBackup() }
                    Button("Restore Settings…") { restoreBackup() }
                }
                if !backupMessage.isEmpty { Text(backupMessage).font(.callout) }
            }
            .padding(.top, 20)
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Flowy Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConfigBackup.write(model.config, to: url)
            backupMessage = "Saved settings exported."
        } catch {
            backupMessage = "Could not export settings. Choose a new file name."
        }
    }

    private func restoreBackup() {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let confirmation = NSAlert()
        confirmation.alertStyle = .warning
        confirmation.messageText = "Replace saved settings?"
        confirmation.informativeText = "Restoring replaces preferences and unsaved edits, not history. Optional processors remain off. Launch at login is unchanged."
        confirmation.addButton(withTitle: "Cancel")
        confirmation.addButton(withTitle: "Restore")
        guard confirmation.runModal() == .alertSecondButtonReturn else { return }
        autosaveTask?.cancel()
        do {
            try workspace.restoreBackup(from: url) { try model.saveConfig($0, preloadRecognition: false) }
            backupMessage = "Settings restored. History was not changed."
        } catch {
            backupMessage = "Could not restore settings. Saved settings and history were not changed."
        }
    }

    // MARK: – Shared components

    private var permissionSummary: String {
        if !model.permissions.microphoneAuthorized { return "Microphone access needed." }
        if model.config.recognitionBackend == .apple && !model.permissions.speechAuthorized {
            return "Apple needs Speech Recognition access."
        }
        return model.permissions.accessibilityTrusted ? "Access granted." : "Accessibility is optional. Clipboard only."
    }

    private var setupButton: some View {
        Button("Permissions & Setup…") {
            (NSApp.delegate as? AppDelegate)?.resumeSetup()
        }
    }

    private func tabTitle(_ s: String) -> some View {
        HStack(spacing: 10) {
            Text(s)
                .font(.system(size: 25, weight: .semibold))
                .tracking(-0.65)
                .accessibilityAddTraits(.isHeader)
            if model.status != .idle {
                Image(systemName: model.status.systemImageName)
                    .foregroundStyle(statusDot)
                    .accessibilityLabel(model.status.label)
            }
        }
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func settingsSection<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .toggleStyle(.switch)
        .background(LinearGradient(colors: [Color.primary.opacity(0.061), Color.primary.opacity(0.038)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(ink.rule.opacity(contrast == .increased ? 1 : 0.35), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func row<C: View>(_ label: String, symbol: String? = nil, @ViewBuilder control: () -> C) -> some View {
        let title = Group {
            if let symbol {
                Label(label, systemImage: symbol).labelStyle(PreferenceLabel())
            } else {
                Text(label).font(.system(size: 14, weight: .medium))
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title.fixedSize()
                Spacer(minLength: 8)
                control()
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                control()
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 14)
    }

    private var statDivider: some View {
        G.border.frame(width: 1, height: 30)
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.callout)
                .foregroundStyle(ink.caption)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(G.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    private var ollamaStatusColor: Color {
        switch ollamaManager.installStatus {
        case .running:      G.teal
        case .installing,
             .checking:     G.warn
        case .notInstalled,
             .stopped:      G.danger.opacity(0.8)
        }
    }

    @ViewBuilder
    private var ollamaStatusAction: some View {
        switch ollamaManager.installStatus {
        case .notInstalled:
            Button("Install") {
                Task { await ollamaManager.installOllama() }
            }
            .buttonStyle(NudgeBtn())
        case .stopped:
            Button("Start") {
                ollamaManager.startServer(endpoint: draft.ollamaEndpoint)
            }
            .buttonStyle(NudgeBtn())
        default:
            EmptyView()
        }
    }

    private func recommendedModelRow(_ model: RecommendedModel) -> some View {
        let state = ollamaManager.pullStates[model.name]
        let installed = ollamaManager.isInstalled(model.name)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(G.text)
                    Text(model.sizeLabel)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(G.faint)
                }
                Text(model.tagline)
                    .font(.system(size: 10))
                    .foregroundStyle(G.dim)
                if let state {
                    Text(modelPullLabel(state))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(state.error == nil ? G.faint : G.danger)
                }
            }

            Spacer()

            if installed {
                Button(draft.ollamaModel == model.name ? "Selected" : "Use") {
                    draft.ollamaModel = model.name
                }
                .buttonStyle(NudgeBtn())
                .disabled(draft.ollamaModel == model.name)
            } else if state != nil {
                Button("Cancel") {
                    ollamaManager.cancelPull(model.name)
                }
                .buttonStyle(NudgeBtn())
            } else {
                Button("Pull") {
                    ollamaManager.pullModel(model.name, endpoint: draft.ollamaEndpoint)
                }
                .buttonStyle(NudgeBtn())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { ink.rule.frame(height: 1) }
    }

    private func modelPullLabel(_ state: ModelPullState) -> String {
        if let error = state.error { return error }
        if state.done { return "installed" }
        if let progress = state.progress {
            return "\(Int((progress * 100).rounded()))%"
        }
        return "starting"
    }

    private func formatCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60

        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 {
            return secs > 0 ? "\(minutes)m \(secs)s" : "\(minutes)m"
        }
        return "\(secs)s"
    }

    // MARK: – Logic

    private var outputModeBinding: Binding<OutputMode> {
        Binding(get: { draft.outputMode }, set: { mode in
            draft.outputMode = mode
            workspace.flush()
        })
    }

    private var inputDeviceBinding: Binding<String> {
        Binding(get: { draft.inputDevice ?? "" },
                set: { draft.inputDevice = $0.isEmpty ? nil : $0 })
    }

    private var recognitionLocaleBinding: Binding<String> {
        Binding(get: { draft.recognitionLocaleIdentifier ?? "" },
                set: { draft.recognitionLocaleIdentifier = $0.isEmpty ? nil : $0 })
    }

    private var activeToneBinding: Binding<String> {
        Binding(get: { draft.activeToneID ?? "" },
                set: { draft.activeToneID = $0.isEmpty ? nil : $0 })
    }

    private var disabledAppsBinding: Binding<String> {
        Binding(get: { draft.disabledAppBundleIDs.joined(separator: ", ") },
                set: { draft.disabledAppBundleIDs = Self.bundleIDs(from: $0) })
    }

    private var clipboardOnlyAppsBinding: Binding<String> {
        Binding(get: { draft.clipboardOnlyAppBundleIDs.joined(separator: ", ") },
                set: { draft.clipboardOnlyAppBundleIDs = Self.bundleIDs(from: $0) })
    }

    private var statusDot: Color {
        switch model.status {
        case .idle:         return G.faint
        case .recording:    return G.danger
        case .transcribing: return G.text
        }
    }

    private func refreshDevices() { devices = AudioDeviceManager.inputDevices() }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            workspace.flush()
        }
    }

    private static var supportedSpeechLocales: [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .sorted { localeDisplayName($0) < localeDisplayName($1) }
    }

    private static func localeDisplayName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    private static func bundleIDs(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
