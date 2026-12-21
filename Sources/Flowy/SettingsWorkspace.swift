import SwiftUI

@MainActor
final class SettingsWorkspace: ObservableObject {
    typealias Entry = LanguageToolsEditor.Entry
    @Published var draft: AppConfig
    @Published var edits = LanguageToolsEditor.Edits()
    @Published private(set) var entries: [Entry]
    @Published var message = ""
    var hasPendingPreferences: Bool { draft != saved }
    private var retry: LanguageToolsEditor.Edits.Draft?
    var editorBinding: Binding<LanguageToolsEditor.Edits> {
        Binding(get: { self.edits }, set: { value in
            // commit() clears its value-type draft before the callback, but writes
            // that value back through the Binding *after* the callback returns.
            var next = value
            if let retry = self.retry {
                next.drafts[retry.entry.kind] = retry
                self.retry = nil
            }
            self.edits = next
        })
    }
    private var saved: AppConfig
    private let current: () -> AppConfig
    private let persist: (AppConfig) throws -> AppConfig

    init(current: @escaping () -> AppConfig, persist: @escaping (AppConfig) throws -> AppConfig) {
        self.current = current
        self.persist = persist
        let config = current()
        saved = config
        draft = config
        entries = Self.rows(config)
    }

    private static func rows(_ config: AppConfig) -> [Entry] {
        config.vocabulary.map { Entry(kind: .vocabulary, key: $0) }
        + config.dictionary.sorted { $0.key < $1.key }.map { Entry(kind: .replacement, key: $0.key, text: $0.value) }
        + config.snippets.sorted { $0.key < $1.key }.map { Entry(kind: .snippet, key: $0.key, text: $0.value) }
    }

    @discardableResult
    func flush() -> Bool {
        if draft == saved { return true }
        return commit(draft)
    }

    func restoreBackup(from url: URL, persistBackup: (AppConfig) throws -> Void) throws {
        guard current() == saved else { throw BackupConflict.changedElsewhere }
        let imported = try ConfigBackup.read(from: url)
        var next = imported
        // Restoring preferences is not consent to enable providers or login items.
        next.autostart = saved.autostart
        next.ollamaEnabled = false
        next.translationEnabled = false
        try persistBackup(next)
        discardAndReload()
    }

    private enum BackupConflict: LocalizedError {
        case changedElsewhere

        var errorDescription: String? { "Settings changed elsewhere. Reload before restoring a backup." }
    }

    private func commit(_ value: AppConfig) -> Bool {
        guard current() == saved else {
            message = "Settings changed elsewhere. Reload saved settings before editing again."
            return false
        }
        guard value.customInstruction.utf8.count <= 4096 || value.customInstruction == saved.customInstruction else {
            message = "Shorten the custom instruction to 4096 UTF-8 bytes or fewer."
            return false
        }
        do {
            let clean = try persist(value)
            saved = clean
            draft = clean
            message = ""
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func save(_ entry: Entry, replacing original: Entry?) {
        let submitted = LanguageToolsEditor.Edits.Draft(entry: entry, isEditing: original != nil, attemptedSave: true)
        guard entries.first(where: { $0.id == entry.id }) == original else {
            message = "This entry changed. Cancel the draft and edit the current entry."
            retry = submitted
            return
        }
        guard submitted.issue(in: entries) == nil, entry.key.utf8.count <= 256,
              entry.kind != .snippet || entry.text.utf8.count <= 65_536 else {
            message = "Use a unique phrase of up to 256 UTF-8 bytes and snippet text of up to 65536 bytes."
            retry = submitted
            return
        }
        var updated = entry
        let phrase = entry.key.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch entry.kind {
        case .vocabulary: updated.key = phrase
        case .snippet: updated.key = phrase.lowercased()
        case .replacement:
            updated.key = entry.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            updated.text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var next = entries
        if let index = next.firstIndex(where: { $0.id == entry.id }) { next[index] = updated }
        else { next.append(updated) }
        if !apply(next) { retry = submitted }
    }

    func remove(_ entry: Entry) {
        guard entries.contains(entry) else { return }
        _ = apply(entries.filter { $0.id != entry.id })
    }

    private func apply(_ next: [Entry]) -> Bool {
        var config = draft
        config.vocabulary = []
        config.dictionary = [:]
        config.snippets = [:]
        for row in next {
            switch row.kind {
            case .vocabulary: config.vocabulary.append(row.key)
            case .replacement: config.dictionary[row.key] = row.text
            case .snippet: config.snippets[row.key] = row.text
            }
        }
        guard commit(config) else { return false }
        entries = next
        return true
    }

    func discardAndReload() {
        saved = current()
        draft = saved
        entries = Self.rows(saved)
        edits = .init()
        retry = nil
        message = ""
    }
}
