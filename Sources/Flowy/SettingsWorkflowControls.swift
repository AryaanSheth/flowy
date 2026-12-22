import SwiftUI

struct ProviderStatusControl: View {
    let status: OllamaInstallStatus
    let refresh: @MainActor () async -> Void
    @State private var refreshing = false

    var body: some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Button("Refresh") {
                refreshing = true
                Task { await refresh(); refreshing = false }
            }
            .disabled(refreshing)
            .accessibilityLabel("Refresh local model status")
        }
    }

    private var label: String {
        switch status {
        case .checking: refreshing ? "Checking…" : "Refresh to check"
        case .notInstalled: "Not installed"
        case .stopped: "Stopped"
        case .running: "Running"
        case .installing: "Installing"
        }
    }
}

struct ModeSettingsControls: View {
    @Binding var draft: AppConfig
    @Binding var bundleID: String
    @Binding var ruleMode: DictationMode

    private var ruleKey: String { bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var validID: Bool {
        !ruleKey.isEmpty && ruleKey.utf8.allSatisfy { byte in
            (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 46
        } && !ruleKey.components(separatedBy: ".").contains("")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
            Text("Dictation mode").font(.headline).accessibilityAddTraits(.isHeader)
            ValueMenu(title: "Next recording", selection: $draft.selectedMode, value: draft.selectedMode?.rawValue.capitalized ?? "Automatic") {
                Text("Automatic").tag(nil as DictationMode?)
                ForEach(DictationMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            Text("Automatic uses the app rule, then the default. An explicit mode overrides both. Changes apply to the next recording.")
            ValueMenu(title: "Default mode", selection: $draft.defaultMode, value: draft.defaultMode.rawValue.capitalized) { modeOptions }
            Text("Legacy keeps your tone and polish settings. Raw leaves recognition unchanged. Message capitalizes; Mail also adds ending punctuation; Note makes bulleted lines.")
            Text("App rules").font(.headline)
            ForEach(draft.appModes.keys.sorted(), id: \.self) { key in
                VStack(alignment: .leading) {
                    ValueMenu(title: key, selection: Binding(get: { draft.appModes[key] ?? draft.defaultMode },
                                                            set: { draft.appModes[key] = $0 }),
                              value: (draft.appModes[key] ?? draft.defaultMode).rawValue.capitalized) { modeOptions }
                    Button("Remove rule") { draft.appModes.removeValue(forKey: key) }
                        .accessibilityLabel("Remove rule for \(key)")
                }
            }
            TextField("App bundle ID (e.g. com.apple.TextEdit)", text: $bundleID)
            ValueMenu(title: "New rule mode", selection: $ruleMode, value: ruleMode.rawValue.capitalized) { modeOptions }
            if !bundleID.isEmpty && (!validID || draft.appModes[ruleKey] != nil) {
                Text(validID ? "That app already has a rule. Edit it above." : "Use letters, digits, hyphens and dots with no empty segments.")
            }
            Button("Add app rule") { draft.appModes[ruleKey] = ruleMode; bundleID = "" }
                .disabled(!validID || draft.appModes[ruleKey] != nil)
            TextField("Custom mode instruction", text: $draft.customInstruction, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            Text("“uppercase” and “lowercase” work locally. Other instructions need separately enabled local polish. If unavailable, deterministic text is kept. Limit: 4096 UTF-8 bytes.")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var modeOptions: some View {
        ForEach(DictationMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
    }
}

struct LatestTranscriptRecovery: View {
    let result: TranscriptResult?
    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
            Text("Latest recording · this session").font(.headline).accessibilityAddTraits(.isHeader)
            if let result {
                Text(verbatim: result.text).textSelection(.enabled)
                HStack {
                    Button("Copy") { TextOutput.copyToClipboard(result.text) }
                    Text(result.mode.rawValue.capitalized).foregroundStyle(.secondary)
                }
                if !result.original.utf16.elementsEqual(result.text.utf16) {
                    DisclosureGroup("Original") {
                        Text(verbatim: result.original).textSelection(.enabled)
                    }
                }
            } else {
                Text("No recording available for recovery in this session.").foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingsLanguageControls: View {
    @ObservedObject var workspace: SettingsWorkspace
    var body: some View {
        let presented = workspace.entries
        VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
            LanguageToolsEditor(entries: presented, edits: workspace.editorBinding, onSave: { entry in
                workspace.save(entry, replacing: presented.first { $0.id == entry.id })
            }, onRemove: { id in
                if let entry = presented.first(where: { $0.id == id }) { workspace.remove(entry) }
            })
        }
    }
}
