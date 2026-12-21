import XCTest
@testable import Flowy

final class Row11LocalStateTests: XCTestCase {
    func testLegacyEntriesSurviveMigrationDeletionAndCLIRestart() throws {
        try withState { directory, defaults in
            let store = TranscriptHistory(directory: directory)
            defaults.set(["old needle", "keep this", "old needle"], forKey: "history.entries")
            let legacy = try store.migrate(from: defaults)
            XCTAssertEqual(legacy.map(\.text), ["old needle", "keep this", "old needle"])
            XCTAssertEqual(Set(legacy.map(\.id)).count, 3)
            XCTAssertNil(defaults.object(forKey: "history.entries"))
            let newest = HistoryEntry(text: "Polished result", original: "fresh needle")
            _ = try store.apply(.append(newest), legacyDefaults: defaults)

            let config = AppConfig(historySize: 1, ollamaEnabled: true)
            let reloaded = try TranscriptHistory(directory: directory).load()
            XCTAssertEqual(reloaded.count, 4)
            XCTAssertEqual(reloaded.first?.reprocess(config: config, mode: .mail), "Fresh needle.")
            XCTAssertEqual(reloaded.last?.reprocess(config: config, mode: .note), "• old needle")

            let status = try cli(directory, "status")
            XCTAssertEqual(status.code, 0)
            XCTAssertTrue(status.output.contains("History entries: 4"))
            XCTAssertFalse(status.output.contains("needle"))
            XCTAssertTrue(status.error.isEmpty)
            let search = try cli(directory, "history", "search", "NEEDLE")
            XCTAssertEqual(search.code, 0)
            XCTAssertEqual(search.output.split(separator: "\n").map(String.init),
                           [legacy[0].id.uuidString, legacy[2].id.uuidString])
            XCTAssertTrue(search.error.isEmpty)
            let exported = try cli(directory, "history", "export", newest.id.uuidString)
            XCTAssertEqual(exported.code, 0)
            XCTAssertEqual(exported.output, "Polished result")
            XCTAssertTrue(exported.error.isEmpty)

            _ = try store.apply(.delete(legacy[0].id), legacyDefaults: defaults)
            XCTAssertEqual(try cli(directory, "history", "search", "needle").output, "\(legacy[2].id)\n")
            let deleted = try cli(directory, "history", "export", legacy[0].id.uuidString)
            XCTAssertEqual(deleted.code, 1)
            XCTAssertTrue(deleted.output.isEmpty)
            XCTAssertFalse(deleted.error.contains("needle"))
            _ = try store.apply(.clear, legacyDefaults: defaults)
            XCTAssertTrue(try TranscriptHistory(directory: directory).migrate(from: defaults).isEmpty)
            let cleared = try cli(directory, "history", "search", "needle")
            XCTAssertEqual(cleared.code, 0)
            XCTAssertTrue(cleared.output.isEmpty)
        }
    }

    @MainActor
    func testInvalidRestoreLeavesSavedConfigHistoryAndDraftBytesIntact() throws {
        try withState { directory, defaults in
            let url = directory.appendingPathComponent("config.json")
            var live = AppConfig(dictionary: ["dummy": "preserve this"])
            try live.save(to: url)
            let historyURL = directory.appendingPathComponent("history.json")
            let history = TranscriptHistory(directory: directory)
            _ = try history.apply(.append(.init(text: "saved dummy transcript")), legacyDefaults: defaults)
            let configBefore = try Data(contentsOf: url)
            let historyBefore = try Data(contentsOf: historyURL)
            let workspace = SettingsWorkspace(current: { live }, persist: { live = $0; return live })
            workspace.draft.feedbackSoundsEnabled = false
            let backup = directory.appendingPathComponent("invalid.json")

            for invalid in ["{", "{}", #"{"hotkey":"Alt+Space","historeSize":3}"#,
                            #"{"schemaVersion":100,"hotkey":"Alt+Space"}"#,
                            #"{"dictionary":{"dummy":4}}"#, #"{"hotkey":null}"#] {
                try Data(invalid.utf8).write(to: backup)
                XCTAssertThrowsError(try workspace.restoreBackup(from: backup) { candidate in
                    try candidate.save(to: url)
                    live = candidate
                })
                XCTAssertEqual(try cli(directory, "config", "validate", backup.path).code, 1)
                XCTAssertEqual(try Data(contentsOf: url), configBefore)
                XCTAssertEqual(try Data(contentsOf: historyURL), historyBefore)
                XCTAssertTrue(workspace.hasPendingPreferences)
                XCTAssertFalse(workspace.draft.feedbackSoundsEnabled)
            }
        }
    }

    @MainActor
    func testExplicitRestoreAndExportPreserveLegacyPreferencesWithoutReenablingProviders() throws {
        try withState { directory, defaults in
            let url = directory.appendingPathComponent("config.json")
            var live = AppConfig(autostart: true)
            try live.save(to: url)
            let history = TranscriptHistory(directory: directory)
            let entry = HistoryEntry(text: "a dummy transcript")
            _ = try history.apply(.append(entry), legacyDefaults: defaults)
            let workspace = SettingsWorkspace(current: { live }, persist: { live = $0; return live })
            let backup = directory.appendingPathComponent("legacy.json")
            try Data(#"{"schemaVersion":7,"historySize":1,"dictionary":{"team  alpha":"KEEP","team alpha":"OTHER"},"ollamaEnabled":true,"translationEnabled":true,"saveTranscriptHistory":false}"#.utf8)
                .write(to: backup)

            try workspace.restoreBackup(from: backup) { candidate in
                try candidate.save(to: url)
                live = candidate
            }
            let restored = try ConfigBackup.read(from: url)
            XCTAssertEqual(restored.dictionary, ["team  alpha": "KEEP", "team alpha": "OTHER"])
            XCTAssertEqual(restored.historySize, 1)
            XCTAssertFalse(restored.saveTranscriptHistory)
            XCTAssertTrue(restored.autostart)
            XCTAssertFalse(restored.ollamaEnabled)
            XCTAssertFalse(restored.translationEnabled)
            XCTAssertEqual(try history.load(), [entry])
            XCTAssertFalse(workspace.hasPendingPreferences)
            let export = directory.appendingPathComponent("backup.json")
            XCTAssertFalse(FileManager.default.fileExists(atPath: export.path))
            XCTAssertEqual(try cli(directory, "config", "export", export.path).code, 0)
            XCTAssertEqual(try ConfigBackup.read(from: export), restored)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: export.path)[.posixPermissions] as? Int, 0o600)
            XCTAssertFalse(try String(contentsOf: export, encoding: .utf8).contains(entry.text))
            let existingBytes = try Data(contentsOf: url)
            XCTAssertEqual(try cli(directory, "config", "export", url.path).code, 1)
            XCTAssertEqual(try Data(contentsOf: url), existingBytes)
        }
    }

    func testCorruptHistoryIsNotOverwrittenByAnEdit() throws {
        try withState { directory, defaults in
            let url = directory.appendingPathComponent("history.json")
            let unreadable = Data("not a history snapshot".utf8)
            try unreadable.write(to: url)
            let store = TranscriptHistory(directory: directory)

            XCTAssertThrowsError(try store.apply(.append(.init(text: "new")), legacyDefaults: defaults))

            XCTAssertEqual(try Data(contentsOf: url), unreadable)
        }
    }

    private func withState(_ run: (URL, UserDefaults) throws -> Void) throws {
        let name = "FlowyRow11Tests-\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try run(directory, defaults)
    }

    private func cli(_ directory: URL, _ arguments: String...) throws -> (code: Int32, output: String, error: String) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Flowy")
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = binary
        process.arguments = ["--local", "--state-dir", directory.path] + arguments
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let error = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self))
    }
}
