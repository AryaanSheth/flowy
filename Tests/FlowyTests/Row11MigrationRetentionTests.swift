import XCTest
@testable import Flowy

final class Row11MigrationRetentionTests: XCTestCase {
    private let key = "history.entries"

    private func withStore(_ run: (TranscriptHistory, UserDefaults) throws -> Void) throws {
        let name = "Row11History-\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try run(TranscriptHistory(directory: directory), defaults)
    }

    func testBlockedReplacementLeavesBothSourcesForRetry() throws {
        try withStore { store, defaults in
            _ = try store.apply(.clear, legacyDefaults: defaults)
            let url = store.directory.appendingPathComponent("history.json")
            let before = try Data(contentsOf: url)
            let legacy = ["legacy-only"]
            defaults.set(legacy, forKey: key)
            XCTAssertEqual(defaults.stringArray(forKey: key), legacy)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
            XCTAssertThrowsError(try store.apply(.append(.init(text: "new")), legacyDefaults: defaults))
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertEqual(defaults.stringArray(forKey: key), legacy)
            XCTAssertEqual(try store.migrate(from: defaults).map(\.text), legacy)
        }
    }

    func testStartupReconcilesSplitSourcesAndReplayPreservesIDs() throws {
        try withStore { store, defaults in
            let prior = HistoryEntry(text: "snapshot", original: "raw")
            _ = try store.apply(.append(prior), legacyDefaults: defaults)
            let legacy = ["repeat", "middle", "repeat"]
            defaults.set(legacy, forKey: key)
            let imported = try store.migrate(from: defaults)
            XCTAssertEqual(imported.map(\.text), ["snapshot"] + legacy)
            XCTAssertEqual(Set(imported.map(\.id)).count, 4)
            XCTAssertEqual(try store.load(), imported)
            XCTAssertNil(defaults.object(forKey: key))
            defaults.set(legacy, forKey: key) // Interrupted after publication, before key retirement.
            XCTAssertEqual(try store.migrate(from: defaults), imported)
            XCTAssertNil(defaults.object(forKey: key))
        }
    }

    func testOldSnapshotOverlapKeepsOrderMultiplicityAndPrivateMode() throws {
        try withStore { store, defaults in
            let url = store.directory.appendingPathComponent("history.json")
            let old = #"[{"id":"DF869D81-FBBC-40D6-B26B-5625C833AB28","text":"same"}]"#
            try Data(old.utf8).write(to: url)
            let original = try XCTUnwrap(store.load().first)
            let legacy = ["new", "same", "same"]
            defaults.set(legacy, forKey: key)
            let merged = try store.migrate(from: defaults)
            XCTAssertEqual(merged.map(\.text), legacy)
            XCTAssertTrue(merged.contains(original))
            XCTAssertEqual(Set(merged.map(\.id)).count, 3)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
            defaults.set(legacy, forKey: key)
            XCTAssertEqual(try store.migrate(from: defaults), merged)
        }
    }

    func testEarlierDuplicateDoesNotMaskAlreadyImportedSuffix() throws {
        try withStore { store, defaults in
            defaults.set(["repeat", "middle", "repeat"], forKey: key)
            let prior = try store.migrate(from: defaults)
            defaults.set(["middle", "repeat"], forKey: key)
            XCTAssertEqual(try store.migrate(from: defaults), prior)
        }
    }

    func testMalformedLegacyValueIsNotRetiredOrOverwritten() throws {
        try withStore { store, defaults in
            defaults.set(Data([0xff]), forKey: key)
            XCTAssertThrowsError(try store.migrate(from: defaults))
            XCTAssertEqual(defaults.data(forKey: key), Data([0xff]))
        }
    }

    func testLoweringLimitKeepsUnmarkedSnapshotAndIndependentLegacyDuplicate() throws {
        try withStore { store, defaults in
            let url = store.directory.appendingPathComponent("history.json")
            let old = #"[{"id":"DF869D81-FBBC-40D6-B26B-5625C833AB28","text":"prior","original":"raw"}]"#
            try Data(old.utf8).write(to: url)
            let original = try XCTUnwrap(store.load().first)
            let first = HistoryEntry(text: "duplicate")
            let second = HistoryEntry(text: "second")
            _ = try store.apply(.append(first, limit: 2), legacyDefaults: defaults)
            defaults.set(["duplicate"], forKey: key)
            let before = try store.apply(.append(second, limit: 2), legacyDefaults: defaults)
            XCTAssertEqual(before.map(\.text), ["second", "duplicate", "prior", "duplicate"])
            let imported = try XCTUnwrap(before.last)
            let newest = HistoryEntry(text: "newest")
            _ = try store.apply(.append(newest, limit: 1), legacyDefaults: defaults)
            XCTAssertEqual(try store.load(), [newest, original, imported])
        }
    }

    func testSavedLimitOneRotatesOnlyNewCapturesAcrossRestart() throws {
        try withStore { store, defaults in
            let config = store.directory.appendingPathComponent("config.json")
            try AppConfig(historySize: 1).save(to: config)
            let limit = try ConfigBackup.read(from: config).historySize
            XCTAssertEqual(limit, 1)
            defaults.set(["one", "two", "one"], forKey: key)
            let backlog = try store.migrate(from: defaults)
            let first = HistoryEntry(text: "first")
            let last = HistoryEntry(text: "last")
            _ = try store.apply(.append(first), legacyDefaults: defaults)
            let reopened = TranscriptHistory(directory: store.directory)
            _ = try reopened.apply(.append(last), legacyDefaults: defaults)
            XCTAssertEqual(try reopened.load().map(\.id), [last.id] + backlog.map(\.id))
        }
    }
}
