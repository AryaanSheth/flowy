import XCTest
@testable import Flowy

final class SettingsWorkspaceTests: XCTestCase {
    @MainActor
    func testLegacyCollidingReplacementBodyEditsPreserveKeysAndSpokenPriority() throws {
        for (key, body, expectedOutput) in [
            ("team  alpha", "EDITED WINNER", "EDITED WINNER"),
            ("team alpha", "EDITED LOSER", "KEEP"),
        ] {
            try withLegacyCollision { store, url, load in
                let baseline = try load()
                XCTAssertEqual(TranscriptPipeline(config: baseline, bundleID: nil).local("team alpha").text, "KEEP")
                let original = try XCTUnwrap(store.entries.first { $0.key == key })
                let binding = store.editorBinding
                binding.wrappedValue.edit(original)
                binding.wrappedValue.drafts[.replacement]?.entry.text = body

                let issue = binding.wrappedValue.commit(.replacement, in: store.entries) {
                    store.save($0, replacing: original)
                }

                XCTAssertNil(issue, key)
                XCTAssertNil(binding.wrappedValue.drafts[.replacement], key)
                var expected = baseline.dictionary
                expected[key] = body
                let disk = try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: url))
                XCTAssertEqual(disk.dictionary, expected, key)
                XCTAssertEqual(TranscriptPipeline(config: try load(), bundleID: nil).local("team alpha").text,
                               expectedOutput, key)
            }
        }
    }

    @MainActor
    func testLegacyCollisionRejectsNewKeysAndRenamesEvenIfNormalizationWouldRestoreKey() throws {
        try withLegacyCollision { store, url, _ in
            let original = try XCTUnwrap(store.entries.first { $0.key == "team  alpha" })
            let binding = store.editorBinding
            let bytes = try Data(contentsOf: url)
            let attempts: [(LanguageToolsEditor.Entry?, String)] = [
                (nil, "team  alpha"),
                (nil, " TEAM\talpha "),
                (original, "team alpha"),
                (original, " team  alpha "),
                (original, "TEAM  ALPHA"),
            ]
            for (replacing, key) in attempts {
                if let replacing { binding.wrappedValue.edit(replacing) }
                else { binding.wrappedValue.add(.replacement) }
                binding.wrappedValue.drafts[.replacement]?.entry.key = key
                binding.wrappedValue.drafts[.replacement]?.entry.text = "MUST NOT SAVE"

                let issue = binding.wrappedValue.commit(.replacement, in: store.entries) {
                    store.save($0, replacing: replacing)
                }

                XCTAssertEqual(issue, .duplicateKey, key)
                XCTAssertEqual(binding.wrappedValue.drafts[.replacement]?.entry.key, key)
                XCTAssertEqual(try Data(contentsOf: url), bytes, key)
                binding.wrappedValue.cancel(.replacement)
            }
        }
    }

    @MainActor
    private func withLegacyCollision(
        _ exercise: (SettingsWorkspace, URL, () throws -> AppConfig) throws -> Void
    ) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try Data(#"{"schemaVersion":7,"dictionary":{"team  alpha":"KEEP","team alpha":"OTHER"}}"#.utf8).write(to: url)
        func load() throws -> AppConfig {
            try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: url)).sanitized()
        }
        var live = try load()
        let store = SettingsWorkspace(current: { live }, persist: {
            try JSONEncoder.flowy.encode($0.sanitized()).write(to: url, options: .atomic)
            live = try load()
            return live
        })
        try exercise(store, url, load)
    }

    @MainActor
    func testLanguageSaveAndPendingAutosavePreserveLegacyWinnersOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try Data(#"{"schemaVersion":7,"dictionary":{"team  alpha":"KEEP","team alpha":"OTHER","red\tflag":"TAB","red flag":"SPACE"}}"#.utf8).write(to: url)
        func load() throws -> AppConfig { try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: url)).sanitized() }
        var live = try load()
        let dictionary = live.dictionary
        let store = SettingsWorkspace(current: { live }, persist: {
            try JSONEncoder.flowy.encode($0.sanitized()).write(to: url, options: .atomic)
            live = try load()
            return live
        })
        store.draft.feedbackSoundsEnabled = false
        store.save(.init(kind: .vocabulary, key: "Aster"), replacing: nil)
        store.save(.init(kind: .snippet, key: "sign off", text: "  Thanks\nA. "), replacing: nil)
        XCTAssertTrue(store.flush())
        let disk = try load()
        XCTAssertEqual(disk.dictionary, dictionary)
        let pipeline = TranscriptPipeline(config: disk, bundleID: nil)
        XCTAssertEqual(pipeline.local("team alpha red flag").text, "KEEP TAB")
        XCTAssertEqual(pipeline.local("sign off").text, "  Thanks\nA. ")
        XCTAssertEqual(pipeline.contextualStrings, ["Aster"])
        XCTAssertFalse(disk.feedbackSoundsEnabled)
        store.draft.defaultMode = .mail
        store.draft.appModes["com.example.notes"] = .note
        store.draft.selectedMode = .custom
        store.draft.customInstruction = "uppercase"
        XCTAssertTrue(store.flush())
        func formatted(_ app: String?) throws -> String {
            TranscriptPipeline(config: try load(), bundleID: app).local("send this").text
        }
        XCTAssertEqual(try formatted("com.example.notes"), "SEND THIS")
        store.draft.selectedMode = nil
        XCTAssertTrue(store.flush())
        XCTAssertEqual(try formatted("com.example.notes"), "• send this")
        XCTAssertEqual(try formatted(nil), "Send this.")
        XCTAssertFalse(try load().ollamaEnabled)
    }

    @MainActor
    func testBindingWritebackRestoresRejectedDraftAndRetriesWithoutOverwritingOtherDraft() throws {
        var live = AppConfig()
        var unavailable = true
        let store = SettingsWorkspace(current: { live }, persist: { candidate in
            if unavailable { throw CocoaError(.fileWriteNoPermission) }
            live = candidate.sanitized()
            return live
        })
        let binding = store.editorBinding
        binding.wrappedValue.add(.vocabulary)
        binding.wrappedValue.add(.snippet)
        binding.wrappedValue.drafts[.snippet]?.entry.key = "closing"
        binding.wrappedValue.drafts[.snippet]?.entry.text = "  Yours\n"
        let id = try XCTUnwrap(binding.wrappedValue.drafts[.snippet]?.entry.id)
        func submit() {
            _ = binding.wrappedValue.commit(.snippet, in: store.entries) { store.save($0, replacing: nil) }
        }
        submit()
        XCTAssertEqual(binding.wrappedValue.drafts[.snippet]?.entry.id, id)
        XCTAssertTrue(live.snippets.isEmpty)
        unavailable = false
        binding.wrappedValue.drafts[.snippet]?.entry.key = String(repeating: "é", count: 129)
        submit()
        XCTAssertEqual(binding.wrappedValue.drafts[.snippet]?.entry.id, id)
        XCTAssertTrue(live.snippets.isEmpty)
        binding.wrappedValue.drafts[.snippet]?.entry.key = "closing"
        submit()
        XCTAssertNil(binding.wrappedValue.drafts[.snippet])
        XCTAssertNotNil(binding.wrappedValue.drafts[.vocabulary])
        XCTAssertEqual(live.snippets, ["closing": "  Yours\n"])
        let original = try XCTUnwrap(store.entries.first)
        var edit = original
        edit.key = " farewell  phrase "
        store.save(edit, replacing: original)
        XCTAssertEqual(store.entries.first?.id, id)
        XCTAssertEqual(live.snippets, ["farewell phrase": "  Yours\n"])
        store.remove(try XCTUnwrap(store.entries.first))
        XCTAssertTrue(live.snippets.isEmpty)
    }

    @MainActor
    func testStaleEditorAndDelayedFlushCannotOverwriteNewerChanges() {
        var live = AppConfig(dictionary: ["old": "A"])
        let store = SettingsWorkspace(current: { live }, persist: { live = $0.sanitized(); return live })
        let original = store.entries[0]
        var edit = original
        edit.key = "new"
        store.save(edit, replacing: original)
        edit.text = "stale"
        store.save(edit, replacing: original)
        XCTAssertEqual(live.dictionary, ["new": "A"])
        XCTAssertFalse(store.message.isEmpty)
        store.draft.feedbackSoundsEnabled = false
        live.selectedMode = .raw
        XCTAssertFalse(store.flush())
        XCTAssertEqual(live.selectedMode, .raw)
        XCTAssertFalse(store.draft.feedbackSoundsEnabled)
    }
}
