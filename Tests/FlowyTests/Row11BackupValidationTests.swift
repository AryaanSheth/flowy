import XCTest
@testable import Flowy

final class Row11BackupValidationTests: XCTestCase {
    @MainActor
    func testDuplicateNamesCannotChangeSavedSettingsDraftOrHistory() throws {
        let cases: [(String, String, String.Encoding)] = [
            ("top-level", #"{"historySize":1,"historySize":8,"ollamaEnabled":true}"#, .utf8),
            ("same value", #"{"historySize":8,"historySize":8}"#, .utf8),
            ("escaped top-level", #"{"historySize":1,"\u0068istorySize":8}"#, .utf8),
            ("nested dictionary", #"{"dictionary":{"alpha":"one","alpha":"two"}}"#, .utf8),
            ("escaped nested map", #"{"snippets":{"a\/b":"one","a/b":"two"}}"#, .utf8),
            ("object in array", #"{"customTones":[{"id":"a","name":"one","na\u006de":"two","prompt":""}]}"#, .utf8),
            ("surrogate pair", #"{"dictionary":{"🚀":"one","\uD83D\uDE80":"two"}}"#, .utf8),
            ("UTF-16 with BOM", "\u{FEFF}" + #"{"historySize":1,"historySize":8}"#, .utf16LittleEndian),
            ("UTF-32 without BOM", #"{"historySize":1,"historySize":8}"#, .utf32BigEndian),
        ]
        try withDirectory { directory in
            let configURL = directory.appendingPathComponent("config.json")
            let backupURL = directory.appendingPathComponent("backup.json")
            let historyURL = directory.appendingPathComponent("history.json")
            let history = [HistoryEntry(text: "synthetic saved transcript")]
            let historyBefore = try JSONEncoder.flowy.encode(history)
            try historyBefore.write(to: historyURL)
            let saved = AppConfig(autostart: true, dictionary: ["keep": "saved"])
            for (label, json, encoding) in cases {
                var live = saved
                try saved.save(to: configURL)
                let configBefore = try Data(contentsOf: configURL)
                let workspace = SettingsWorkspace(current: { live }, persist: { live = $0; return live })
                workspace.draft.feedbackSoundsEnabled = false
                let draftBefore = workspace.draft
                try XCTUnwrap(json.data(using: encoding)).write(to: backupURL)

                XCTAssertThrowsError(try ConfigBackup.read(from: backupURL), label) {
                    XCTAssertTrue($0 is ConfigBackup.Invalid, label)
                }
                var calledPersistence = false
                XCTAssertThrowsError(try workspace.restoreBackup(from: backupURL) { candidate in
                    calledPersistence = true
                    try candidate.save(to: configURL)
                    live = candidate
                }, label) {
                    XCTAssertTrue($0 is ConfigBackup.Invalid, label)
                }
                XCTAssertFalse(calledPersistence, label)
                XCTAssertEqual(live.historySize, saved.historySize, label)
                XCTAssertTrue(try Data(contentsOf: configURL) == configBefore, label)
                XCTAssertTrue(try Data(contentsOf: historyURL) == historyBefore, label)
                XCTAssertEqual(try TranscriptHistory(directory: directory).load(), history, label)
                XCTAssertTrue(workspace.draft == draftBefore, label)
                XCTAssertTrue(workspace.hasPendingPreferences, label)
            }
        }
    }

    @MainActor
    func testUnambiguousLegacyRestoreAndExportKeepExistingSemantics() throws {
        try withDirectory { directory in
            let backupURL = directory.appendingPathComponent("legacy.json")
            let configURL = directory.appendingPathComponent("config.json")
            let exportURL = directory.appendingPathComponent("export.json")
            let json = #"""
            {
                "schemaVersion":7, "history\u0053ize":8, "autostart":false,
                "ollamaEnabled":true, "translationEnabled":true, "saveTranscriptHistory":false,
                "dictionary":{"team alpha":"OTHER","team  alpha":"KEEP"},
                "snippets":{"team alpha":"some \"historySize\": {[]} and \\"},
                "customTones":[{"id":"1","name":"one","prompt":""},{"id":"2","name":"two","prompt":""}],
                "activeToneID":null
            }
            """#
            for encoding in [String.Encoding.utf8, .utf16BigEndian, .utf16LittleEndian, .utf32BigEndian, .utf32LittleEndian] {
                // UTF-32LE with a BOM was not accepted before duplicate checking.
                for bom in encoding == .utf32LittleEndian ? [""] : ["", "\u{FEFF}"] {
                    try XCTUnwrap((bom + json).data(using: encoding)).write(to: backupURL)
                    XCTAssertEqual(try ConfigBackup.read(from: backupURL).historySize, 8, "\(encoding), BOM: \(!bom.isEmpty)")
                }
            }
            try Data(json.utf8).write(to: backupURL)
            var live = AppConfig(autostart: true)
            try live.save(to: configURL)
            let workspace = SettingsWorkspace(current: { live }, persist: { live = $0; return live })
            try workspace.restoreBackup(from: backupURL) { candidate in
                try candidate.save(to: configURL)
                live = candidate
            }
            let saved = try ConfigBackup.read(from: configURL)
            XCTAssertEqual(saved.historySize, 8)
            XCTAssertEqual(saved.dictionary, ["team alpha": "OTHER", "team  alpha": "KEEP"])
            XCTAssertEqual(saved.snippets["team alpha"], #"some "historySize": {[]} and \"#)
            XCTAssertEqual(saved.customTones.map(\.name), ["one", "two"])
            XCTAssertTrue(saved.autostart)
            XCTAssertFalse(saved.ollamaEnabled)
            XCTAssertFalse(saved.translationEnabled)
            XCTAssertFalse(saved.saveTranscriptHistory)
            try ConfigBackup.write(saved, to: exportURL)
            XCTAssertEqual(try ConfigBackup.read(from: exportURL), saved)
        }
    }

    private func withDirectory(_ run: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlowyRow11BackupValidation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        try run(directory)
    }
}
