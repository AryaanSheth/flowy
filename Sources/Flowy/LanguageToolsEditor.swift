import SwiftUI

struct LanguageToolsEditor: View {
    enum Kind: CaseIterable {
        case vocabulary, replacement, snippet

        fileprivate var title: LocalizedStringKey {
            switch self {
            case .vocabulary: return "Vocabulary"
            case .replacement: return "Phrase replacements"
            case .snippet: return "Spoken snippets"
            }
        }

        fileprivate var detail: LocalizedStringKey {
            switch self {
            case .vocabulary: return "Apple Speech uses the first 100 eligible terms. Whisper ignores these hints."
            case .replacement: return "Correct a word or phrase in transcribed text."
            case .snippet: return "Give reusable text a spoken trigger."
            }
        }

        fileprivate var addTitle: LocalizedStringKey {
            switch self {
            case .vocabulary: return "Add Term"
            case .replacement: return "Add Replacement"
            case .snippet: return "Add Snippet"
            }
        }

        fileprivate var keyTitle: LocalizedStringKey {
            switch self {
            case .vocabulary: return "Word or phrase"
            case .replacement: return "Heard phrase"
            case .snippet: return "Spoken trigger"
            }
        }

        fileprivate var textTitle: LocalizedStringKey {
            self == .snippet ? "Expansion" : "Replacement text"
        }
    }

    struct Entry: Identifiable, Equatable {
        let id: UUID
        let kind: Kind
        var key: String
        var text: String

        init(id: UUID = UUID(), kind: Kind, key: String, text: String = "") {
            self.id = id
            self.kind = kind
            self.key = key
            self.text = text
        }
    }

    // The workspace can retain this state when the editor is temporarily unmounted.
    struct Edits {
        struct Draft {
            var entry: Entry
            let isEditing: Bool
            var attemptedSave = false

            func issue(in entries: [Entry]) -> Issue? {
                let key = entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
                let original = isEditing ? entries.first(where: { $0.id == entry.id && $0.kind == entry.kind }) : nil
                if isEditing && original == nil { return .missingEntry }
                if key.isEmpty { return .emptyKey }
                if !key.contains(where: { $0.isLetter || $0.isNumber })
                    || key.unicodeScalars.contains(where: CharacterSet.newlines.contains) {
                    return .invalidKey
                }
                // Only the exact stored replacement key is grandfathered, not a normalized rename.
                let keepsStoredKey = entry.kind == .replacement && original?.key.utf8.elementsEqual(entry.key.utf8) == true
                if !keepsStoredKey && entries.contains(where: {
                    $0.kind == entry.kind && $0.id != entry.id && comparisonKey($0.key) == comparisonKey(key)
                }) { return .duplicateKey }
                if entry.kind != .vocabulary && entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .emptyText
                }
                return nil
            }

            private func comparisonKey(_ key: String) -> String {
                key.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            }
        }

        enum Issue: Equatable {
            case emptyKey, invalidKey, duplicateKey, emptyText, missingEntry

            fileprivate var message: LocalizedStringKey {
                switch self {
                case .emptyKey: return "Enter a word or phrase."
                case .invalidKey: return "Use a single line with at least one letter or number."
                case .duplicateKey: return "That phrase already exists here. Enter a different one."
                case .emptyText: return "Enter the text this phrase should produce."
                case .missingEntry: return "This entry was removed. Cancel and add it as a new entry."
                }
            }
        }

        var drafts: [Kind: Draft] = [:]

        mutating func add(_ kind: Kind) {
            guard drafts[kind] == nil else { return }
            drafts[kind] = Draft(entry: Entry(kind: kind, key: ""), isEditing: false)
        }

        mutating func edit(_ entry: Entry) {
            guard drafts[entry.kind] == nil else { return }
            drafts[entry.kind] = Draft(entry: entry, isEditing: true)
        }

        mutating func cancel(_ kind: Kind) {
            drafts[kind] = nil
        }

        mutating func commit(_ kind: Kind, in entries: [Entry], onSave: (Entry) -> Void) -> Issue? {
            guard var draft = drafts[kind] else { return nil }
            if let issue = draft.issue(in: entries) {
                drafts[kind]?.attemptedSave = true
                return issue
            }
            draft.entry.key = draft.entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
            cancel(kind)
            onSave(draft.entry)
            return nil
        }

        func remove(_ entry: Entry, onRemove: (Entry.ID) -> Void) {
            guard drafts[entry.kind] == nil else { return }
            onRemove(entry.id)
        }
    }

    let entries: [Entry]
    @Binding var edits: Edits
    let onSave: (Entry) -> Void
    let onRemove: (Entry.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
            ForEach(Kind.allCases, id: \.self) { kind in
                if kind != .vocabulary { Divider() }
                LanguageToolsSection(
                    kind: kind,
                    entries: entries.filter { $0.kind == kind },
                    edits: $edits,
                    onSave: onSave,
                    onRemove: onRemove
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LanguageToolsSection: View {
    typealias Entry = LanguageToolsEditor.Entry

    let kind: LanguageToolsEditor.Kind
    let entries: [Entry]
    @Binding var edits: LanguageToolsEditor.Edits
    let onSave: (Entry) -> Void
    let onRemove: (Entry.ID) -> Void

    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case key, text }
    private var draft: LanguageToolsEditor.Edits.Draft? { edits.drafts[kind] }

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                FloweyDesign.SectionHeading(title: kind.title, detail: kind.detail)
                Spacer(minLength: 0)
                if draft == nil {
                    Button { edits.add(kind) } label: {
                        Label(kind.addTitle, systemImage: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(entries) { entry in
                if draft?.entry.id == entry.id {
                    form(editing: true)
                } else {
                    row(entry)
                }
            }
            if let draft {
                if !entries.contains(where: { $0.id == draft.entry.id }) {
                    form(editing: draft.isEditing)
                }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        HStack(alignment: .top, spacing: FloweyDesign.Space.related) {
            VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                Text(entry.key)
                    .font(FloweyDesign.TypeStyle.compact)
                    .fixedSize(horizontal: false, vertical: true)
                if kind != .vocabulary {
                    Text(entry.text)
                        .font(FloweyDesign.TypeStyle.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: FloweyDesign.Space.related) {
                FloweyDesign.Action(title: "Edit") { edits.edit(entry) }
                    .accessibilityLabel(Text("Edit \(entry.key)"))
                FloweyDesign.Action(title: "Remove", role: .destructive) { edits.remove(entry, onRemove: onRemove) }
                    .accessibilityLabel(Text("Remove \(entry.key)"))
            }
            .fixedSize()
            .disabled(draft != nil)
        }
    }

    private func form(editing: Bool) -> some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
            VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                Text(kind.keyTitle).accessibilityHidden(true)
                TextField(kind.keyTitle, text: draftField(\.key))
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .key)
                    .onSubmit {
                        if kind == .vocabulary { save() } else { focusedField = .text }
                    }
            }
            if kind != .vocabulary {
                VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                    Text(kind.textTitle).accessibilityHidden(true)
                    TextField(kind.textTitle, text: draftField(\.text), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit((kind == .snippet ? 3 : 1)...5)
                        .focused($focusedField, equals: .text)
                }
            }
            if let draft, draft.attemptedSave, let issue = draft.issue(in: entries) {
                FloweyDesign.StatusLabel(title: issue.message, symbol: "exclamationmark.circle", tone: .warning)
            }
            HStack(spacing: FloweyDesign.Space.related) {
                FloweyDesign.Action(title: editing ? "Save Changes" : kind.addTitle, prominent: true, perform: save)
                FloweyDesign.Action(title: "Cancel") { edits.cancel(kind) }
            }
        }
        .font(FloweyDesign.TypeStyle.detail)
        .onAppear { focusedField = .key }
        .onExitCommand { edits.cancel(kind) }
    }

    private func draftField(_ field: WritableKeyPath<Entry, String>) -> Binding<String> {
        Binding(
            get: { draft?.entry[keyPath: field] ?? "" },
            set: { edits.drafts[kind]?.entry[keyPath: field] = $0 }
        )
    }

    private func save() {
        if let issue = edits.commit(kind, in: entries, onSave: onSave) {
            focusedField = issue == .emptyText ? .text : .key
        }
    }
}
