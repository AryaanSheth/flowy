import Foundation

struct HistoryEntry: Codable, Equatable, Identifiable {
    let id: UUID
    let text: String
    let original: String?
    // Older snapshots have no marker. Only new captures participate in rotation.
    private let rolling: Bool?
    var isPreserved: Bool { rolling != true }

    init(text: String, original: String? = nil) {
        id = UUID()
        self.text = text
        self.original = original == text ? nil : original
        rolling = true
    }

    fileprivate init(legacyText: String) {
        id = UUID()
        text = legacyText
        original = nil
        rolling = nil
    }

    func reprocess(config: AppConfig, mode: DictationMode) -> String {
        var snapshot = config
        snapshot.selectedMode = mode
        return TranscriptPipeline(config: snapshot, bundleID: nil).local(original ?? text).text
    }
}

/// Only the running app writes history; command-line readers see complete atomic snapshots.
struct TranscriptHistory {
    enum Change {
        case append(HistoryEntry, limit: Int? = nil), delete(UUID), clear
    }

    let directory: URL
    private static let legacyKey = "history.entries"
    private var url: URL { directory.appendingPathComponent("history.json") }

    func load() throws -> [HistoryEntry] {
        try persisted() ?? []
    }

    private func persisted() throws -> [HistoryEntry]? {
        do {
            return try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func migrate(from defaults: UserDefaults) throws -> [HistoryEntry] {
        let stored = try load()
        guard let value = defaults.object(forKey: Self.legacyKey) else { return stored }
        guard let legacy = value as? [String] else { throw CocoaError(.fileReadCorruptFile) }

        // Legacy has no IDs. Match each exact UTF-8 occurrence at most once, in
        // order, against preserved plain text only. Insert gaps without moving
        // snapshot IDs. After an interrupted publish the entire sequence matches.
        var positions: [Data: [Int]] = [:]
        for index in stored.indices.reversed() {
            let entry = stored[index]
            guard entry.isPreserved, entry.original == nil else { continue }
            positions[Data(entry.text.utf8), default: []].append(index)
        }
        var entries: [HistoryEntry] = []
        var storedStart = 0
        var legacyStart = 0
        for (offset, text) in legacy.enumerated() {
            let key = Data(text.utf8)
            while let index = positions[key]?.popLast() {
                guard index >= storedStart else { continue }
                entries.append(contentsOf: stored[storedStart..<index])
                entries.append(contentsOf: legacy[legacyStart..<offset].map(HistoryEntry.init(legacyText:)))
                entries.append(stored[index])
                storedStart = index + 1
                legacyStart = offset + 1
                break
            }
        }
        entries.append(contentsOf: stored[storedStart...])
        entries.append(contentsOf: legacy[legacyStart...].map(HistoryEntry.init(legacyText:)))
        // Even an already matching file may not have been privately published.
        try save(entries)
        defaults.removeObject(forKey: Self.legacyKey)
        return entries
    }

    func apply(_ change: Change, legacyDefaults: UserDefaults) throws -> [HistoryEntry] {
        var entries = try migrate(from: legacyDefaults)
        switch change {
        case .append(let entry, let limit):
            var remaining = max(1, try limit ?? savedLimit())
            entries.insert(entry, at: 0)
            entries.removeAll { item in
                guard !item.isPreserved else { return false }
                guard remaining > 0 else { return true }
                remaining -= 1
                return false
            }
        case .delete(let id): entries.removeAll { $0.id == id }
        case .clear: entries.removeAll()
        }
        try save(entries)
        return entries
    }

    private func savedLimit() throws -> Int {
        let config = directory.appendingPathComponent("config.json")
        guard FileManager.default.fileExists(atPath: config.path) else { return AppConfig().historySize }
        return try ConfigBackup.read(from: config).historySize
    }

    private func save(_ entries: [HistoryEntry]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try LocalPrivateFile.write(JSONEncoder.flowy.encode(entries), to: url, replacing: true)
    }

    static func matching(_ entries: [HistoryEntry], query: String) -> [HistoryEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }
}
