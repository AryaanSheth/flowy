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
    @State private var tab: SettingsPage = .record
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

    init(model: AppModel, shortcut: RegisteredShortcutState) {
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
                header
                if tab == .record {
                    recordTab
                } else {
                    workspaceContent
                }
                if !workspace.message.isEmpty || (model.lastError != nil && tab != .record) { footer }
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
                SettingsNavigation(selection: $tab, rail: rail, signal: ink.signal)
                    .frame(maxWidth: rail ? nil : .infinity)
                    .background(Color.black.opacity(scheme == .dark ? 0.20 : 0.03))
                    .overlay(alignment: rail ? .trailing : .bottom) {
                        ink.rule.frame(width: rail ? 1 : nil, height: rail ? nil : 1)
                    }
                settingsContent
            }
        }
    }

    // MARK: – Header
    private var header: some View {
        HStack(spacing: 10) {
            Text("Flowy")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(G.text)
                .tracking(-0.3)

            Spacer()

            if tab == .record {
                ForEach([SettingsPage.history, .dictionary, .capture]) { destination in
                    let name = destination == .capture ? "Recording settings" : destination.rawValue
                    Button { tab = destination } label: {
                        Image(systemName: destination == .capture ? "slider.horizontal.3" : destination.symbol)
                            .font(.system(size: 15))
                            .foregroundStyle(ink.caption)
                            .frame(width: 26, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .help(name)
                }
            }
            if model.status != .idle {
                Image(systemName: model.status.systemImageName)
                    .foregroundStyle(statusDot)
                    .accessibilityLabel(model.status.label)
            }
            if let error = model.lastError, tab == .record {
                Button { tab = .system } label: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(ink.warning)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(error)
                .help(error)
            }
        }
        .padding(.leading, 82)
        .padding(.trailing, 18)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { if tab != .record { ink.rule.frame(height: 1) } }
    }

    // MARK: – Content
    private var settingsContent: some View {
        ScrollView {
            Group {
                switch tab {
                case .record:     EmptyView()
                case .dictionary: dictionaryTab
                case .history:    historyTab
                case .capture:    captureTab
                case .ai:         aiTab
                case .system:     systemTab
                }
            }
            .id(tab)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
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

    private var recordTab: some View {
        let blocked = model.status == .idle && !canStartRecording
        let recording = model.status == .recording
        let action = blocked ? "Set up access" : recording ? "Stop recording" : "Start recording"
        let accent = recording ? Color(red: 1, green: 0.49, blue: 0.46) : ink.signal
        return VStack(spacing: 18) {
            Spacer(minLength: 12)
            Button {
                if blocked { (NSApp.delegate as? AppDelegate)?.resumeSetup() }
                else if recording { model.stopRecording() }
                else if model.status == .idle { model.startRecording() }
            } label: {
                Image(systemName: recording ? "stop.fill" : model.status == .transcribing ? "ellipsis" : "mic.fill")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(scheme == .dark ? Color.black : .white)
                    .frame(width: 92, height: 92)
                    .background(accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.status == .transcribing)
            .accessibilityLabel(model.status == .transcribing ? "Transcribing" : action)
            .help(blocked ? permissionSummary : action)
            if blocked {
                setupButton.buttonStyle(.plain).foregroundStyle(ink.caption)
            } else if let current = shortcut.effective {
                Button { tab = .capture } label: {
                    HStack(spacing: 5) {
                        ForEach(Array(current.keys.split(separator: "+").enumerated()), id: \.offset) { _, key in
                            Text(String(key))
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(G.fill, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink.caption)
                .help(current.instructions)
                .accessibilityLabel("Edit shortcut. \(current.instructions)")
            } else {
                Button("Set shortcut") { tab = .capture }.buttonStyle(.plain)
            }
            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }

    private var captureTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabTitle("Recording settings")
            HoldRecordButton(isRecording: model.status == .recording, canStart: canStartRecording,
                             onPress: model.startRecording, onRelease: model.stopRecording)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.bottom, 16)
            settingsSection {
                SettingsShortcutEditor(keys: $workspace.draft.hotkey, mode: $workspace.draft.hotkeyMode,
                                       effective: shortcut.effective)

                Divider().padding(.horizontal, 14)

                row("Delivery") {
                    ValueMenu(title: "Delivery", selection: outputModeBinding, value: draft.outputMode.title, showsTitle: false) {
                        ForEach(OutputMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
                Text(model.config.outputMode != .clipboard && !model.permissions.accessibilityTrusted
                     ? "Using clipboard only until Accessibility is enabled."
                     : model.config.outputMode.subtitle)
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 10)

                Divider().padding(.horizontal, 14)

                row("Language") {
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

                row("Engine") {
                    ValueMenu(title: "Engine", selection: $workspace.draft.recognitionBackend,
                              value: draft.recognitionBackend.title, showsTitle: false) {
                        ForEach(RecognitionBackend.allCases) { backend in
                            Text(backend.title).tag(backend)
                        }
                    }
                }

                if draft.recognitionBackend == .whisper {
                    Text("Whisper downloads the selected model on first use. No Speech permission, live streaming, live WPM or auto-stop on silence.")
                        .font(.system(size: 10))
                        .foregroundStyle(G.faint)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }

                Divider().padding(.horizontal, 14)

                // Input device
                row("Microphone") {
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
            DisclosureGroup("Dictation statistics") { statsSummary }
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

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            tabTitle("Dictionary")
            SettingsLanguageControls(workspace: workspace)
            TextField("Preview a spoken phrase", text: $testInput)
                .textFieldStyle(GlassField())
            if !testInput.isEmpty {
                Text(SpokenPhrases(dictionary: draft.dictionary, snippets: draft.snippets).expand(testInput).text)
                    .textSelection(.enabled)
            }
        }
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
            HStack(alignment: .firstTextBaseline) {
                tabTitle("History")
                Spacer()
                Button("Delete All…") { pendingHistoryDeletion = .all }
                .disabled(model.history.isEmpty && model.lastTranscript == nil)
            }
            if let historyError = model.historyError {
                Text(historyError).foregroundStyle(ink.warning)
            }
            LatestTranscriptRecovery(result: model.lastTranscript)
                .font(.system(size: 16))
                .padding(.bottom, FloweyDesign.Space.inset)
            ink.rule.frame(height: 1)
            Toggle("Save new transcripts to history", isOn: $workspace.draft.saveTranscriptHistory)
                .padding(.top, FloweyDesign.Space.related)
            Text("Only text is saved, not audio. Preserved transcripts stay until you delete them. New transcripts have a separate limit: \(model.config.historySize). Each save removes the oldest new transcripts over that limit. Turning saving off keeps existing entries.")
                .font(.callout).foregroundStyle(ink.caption)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Search saved transcripts", text: $historyQuery)
                .textFieldStyle(.roundedBorder)
                .padding(.top, FloweyDesign.Space.inset)
            ValueMenu(title: "Reprocess mode", selection: $reprocessMode, value: reprocessMode.rawValue.capitalized) {
                ForEach(DictationMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(mode)
                }
            }
            Text("Reprocess previews a local text edit using saved settings, without audio, translation, or an AI provider.")
                .font(.callout).foregroundStyle(.secondary)
            if matches.isEmpty {
                Text(model.history.isEmpty ? "No saved transcripts." : "No matching transcripts.")
                    .foregroundStyle(.secondary)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(matches) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: entry.text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                        Text(entry.isPreserved ? "Preserved" : "New")
                            .font(FloweyDesign.TypeStyle.compact)
                            .foregroundStyle(ink.caption)
                        HStack {
                            Button("Copy") { TextOutput.copyToClipboard(entry.text) }
                            Button("Reprocess") {
                                reprocessed = (entry.id, entry.reprocess(config: model.config, mode: reprocessMode))
                            }
                            Spacer()
                            Button("Delete…") { pendingHistoryDeletion = .entry(entry.id) }
                        }
                        if let reprocessed, reprocessed.id == entry.id {
                            Text("Local preview").font(.headline)
                            Text(verbatim: reprocessed.text).textSelection(.enabled)
                            Button("Copy Preview") { TextOutput.copyToClipboard(reprocessed.text) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, FloweyDesign.Space.inset)
                    .overlay(alignment: .top) { ink.rule.frame(height: 1) }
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
                row("Polish with local model") {
                    Toggle("", isOn: $workspace.draft.ollamaEnabled).labelsHidden().tint(G.teal)
                }

                Text("Runs a local Ollama model after transcription and falls back to the original text if polish fails.")
                    .font(.system(size: 10))
                    .foregroundStyle(G.faint)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                Divider().padding(.horizontal, 14)

                row("Ollama") {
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

                row("Endpoint") {
                    TextField("http://localhost:11434", text: $workspace.draft.ollamaEndpoint)
                        .textFieldStyle(GlassField())
                        .frame(width: 220)
                }

                Divider().padding(.horizontal, 14)

                row("Model") {
                    ValueMenu(title: "Model", selection: $workspace.draft.ollamaModel,
                              value: draft.ollamaModel, showsTitle: false) {
                        Text(draft.ollamaModel).tag(draft.ollamaModel)
                        ForEach(ollamaManager.installedModels.filter { $0 != draft.ollamaModel }, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                }

                Divider().padding(.horizontal, 14)

                row("Tone") {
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

                VStack(alignment: .leading, spacing: 8) {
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

            VStack(alignment: .leading, spacing: 10) {
                Text("Recommended models")
                    .font(.system(size: 11))
                    .foregroundStyle(G.faint)
                ForEach(OllamaManager.recommendedModels) { model in
                    recommendedModelRow(model)
                }
            }
        }
    }

    private var systemTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabTitle("System")
            HStack {
                Text("Permissions").font(.headline)
                Spacer()
                setupButton
            }
            .padding(.bottom, 12)
            Text(permissionSummary).foregroundStyle(.secondary)
                .padding(.bottom, 20)
            settingsSection {
                row("Launch at login") {
                    Toggle("", isOn: $workspace.draft.autostart).labelsHidden().tint(G.teal)
                }

                Divider().padding(.horizontal, 14)

                row("Avoid password fields") {
                    Toggle("", isOn: $workspace.draft.avoidSecureTextFields).labelsHidden().tint(G.teal)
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

    private var canStartRecording: Bool {
        model.status == .idle && model.permissions.recordingBlock(for: model.config.recognitionBackend) == nil
    }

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
        Text(s)
            .font(FloweyDesign.Instrument.readout)
            .accessibilityAddTraits(.isHeader)
            .foregroundStyle(G.text)
            .padding(.bottom, 14)
    }

    @ViewBuilder
    private func settingsSection<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .overlay(alignment: .top) { ink.rule.frame(height: 1) }
    }

    private func row<C: View>(_ label: String, @ViewBuilder control: () -> C) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(label).font(.system(size: 13)).fixedSize()
                Spacer(minLength: 8)
                control()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(.system(size: 13))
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
