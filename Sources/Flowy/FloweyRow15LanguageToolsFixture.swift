#if FLOWEY_ROW15_FIXTURE
import AppKit
import SwiftUI

@MainActor
private final class LanguageToolsFixtureStore: ObservableObject {
    typealias Entry = LanguageToolsEditor.Entry
    typealias Kind = LanguageToolsEditor.Kind
    typealias Issue = LanguageToolsEditor.Edits.Issue

    @Published var entries: [Entry]
    @Published var edits = LanguageToolsEditor.Edits()
    private(set) var saves: [Entry] = []
    private(set) var removals: [Entry.ID] = []

    init(populated: Bool) {
        entries = populated ? [
            Entry(kind: .vocabulary, key: "Quasar Lab"),
            Entry(kind: .replacement, key: "by the way", text: "BTW"),
            Entry(kind: .snippet, key: "insert QA signature", text: "Regards,\nQA Desk")
        ] : []
    }

    func save(_ entry: Entry) {
        saves.append(entry)
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    func remove(_ id: Entry.ID) {
        removals.append(id)
        entries.removeAll { $0.id == id }
    }

    func commit(_ kind: Kind) -> Issue? {
        edits.commit(kind, in: entries, onSave: save)
    }
}

private struct LanguageToolsFixtureView: View {
    @ObservedObject var store: LanguageToolsFixtureStore

    var body: some View {
        LanguageToolsEditor(entries: store.entries, edits: $store.edits, onSave: store.save, onRemove: store.remove)
            .padding(FloweyDesign.Space.section)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(FloweyDesign.canvas)
            .environment(\.controlActiveState, .key)
    }
}

@main
@MainActor
private enum FloweyRow15LanguageToolsFixture {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("""
                row15-language-tools: \(error)
                Usage: row15-language-tools light|dark 312|520 empty|populated|invalid output.png
                       row15-language-tools check

                """.utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["check"] {
            try exercise()
            return
        }
        guard args.count == 4, ["light", "dark"].contains(args[0]),
              let width = Int(args[1]), [312, 520].contains(width),
              ["empty", "populated", "invalid"].contains(args[2])
        else { throw Failure("invalid arguments") }

        let store = LanguageToolsFixtureStore(populated: args[2] != "empty")
        if args[2] == "invalid" {
            store.edits.add(.snippet)
            store.edits.drafts[.snippet]?.entry.key = "   "
            store.edits.drafts[.snippet]?.entry.text = "Thanks,\nSample Team"
            guard store.commit(.snippet) == .emptyKey,
                  store.edits.drafts[.snippet]?.entry.text == "Thanks,\nSample Team",
                  store.saves.isEmpty
            else { throw Failure("Invalid snippet was committed or lost its draft") }
        }
        try capture(store: store, width: width, dark: args[0] == "dark", to: URL(fileURLWithPath: args[3]))
    }

    private static func capture(store: LanguageToolsFixtureStore, width: Int, dark: Bool, to url: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard app.activationPolicy() == .prohibited else { throw Failure("Activation was not prohibited") }
        let bounds = NSRect(x: 0, y: 0, width: width, height: 720)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: LanguageToolsFixtureView(store: store))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(bounds.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.20))
        host.layoutSubtreeIfNeeded()
        guard !window.isVisible, host.bounds == bounds,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: width * 2, pixelsHigh: Int(bounds.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Failure("Could not render an offscreen bitmap at the requested dimensions") }
        bitmap.size = bounds.size
        host.cacheDisplay(in: bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure("No PNG data") }
        try data.write(to: url, options: .atomic)
        print("appearance=\(host.effectiveAppearance.name.rawValue) bounds=\(host.bounds) visible=\(window.isVisible) file=\(url.lastPathComponent)")
    }

    private static func exercise() throws {
        let store = LanguageToolsFixtureStore(populated: false)
        store.edits.add(.vocabulary)
        store.edits.drafts[.vocabulary]?.entry.key = "  Quasar Lab  "
        guard store.commit(.vocabulary) == nil,
              let term = store.entries.first, term.key == "Quasar Lab",
              term.kind == .vocabulary, term.text.isEmpty, store.saves == [term]
        else { throw Failure("Vocabulary add callback or trimming") }
        store.edits.add(.vocabulary)
        store.edits.drafts[.vocabulary]?.entry.key = " quasar\t  LAB "
        guard store.commit(.vocabulary) == .duplicateKey,
              store.edits.drafts[.vocabulary]?.entry.key == " quasar\t  LAB "
        else { throw Failure("Duplicate term was committed or draft changed") }
        store.edits.drafts[.vocabulary]?.entry.key = "###"
        guard store.commit(.vocabulary) == .invalidKey else { throw Failure("Symbol-only term was accepted") }
        store.edits.remove(term, onRemove: store.remove)
        store.edits.cancel(.vocabulary)
        guard store.saves == [term], store.entries == [term], store.removals.isEmpty
        else { throw Failure("Invalid term, blocked removal or cancel changed caller state") }
        store.edits.edit(term)
        store.edits.drafts[.vocabulary]?.entry.key = "QUASAR Lab"
        guard store.commit(.vocabulary) == nil,
              let edited = store.entries.first, edited.id == term.id, edited.key == "QUASAR Lab"
        else { throw Failure("Vocabulary edit did not retain row identity") }
        store.edits.remove(edited, onRemove: store.remove)
        guard store.removals == [term.id], store.entries.isEmpty else { throw Failure("Vocabulary removal callback") }
        print("vocabulary: add/trim, duplicate/invalid + draft retention, cancel, case edit by stable ID, remove")

        store.edits.add(.replacement)
        store.edits.drafts[.replacement]?.entry.key = "by the way"
        guard store.commit(.replacement) == .emptyText, store.saves.count == 2,
              store.edits.drafts[.replacement]?.entry.key == "by the way"
        else { throw Failure("Blank replacement emitted a save or lost the phrase") }
        store.edits.drafts[.replacement]?.entry.text = "BTW"
        guard store.commit(.replacement) == nil,
              let replacement = store.entries.first, replacement.kind == .replacement,
              replacement.key == "by the way", replacement.text == "BTW"
        else { throw Failure("Replacement add callback") }
        store.edits.edit(replacement)
        store.edits.drafts[.replacement]?.entry.text = "By the way:"
        guard store.commit(.replacement) == nil, let editedReplacement = store.entries.first,
              editedReplacement.text == "By the way:", editedReplacement.id == replacement.id
        else { throw Failure("Replacement edit callback") }
        store.edits.remove(editedReplacement, onRemove: store.remove)
        guard store.removals.last == replacement.id, store.entries.isEmpty else { throw Failure("Replacement removal callback") }
        print("replacement: incomplete text rejected, surviving phrase recovered, add, edit by stable ID, remove")

        let signature = "Regards,\nQA Desk"
        store.edits.add(.snippet)
        store.edits.drafts[.snippet]?.entry.text = signature
        guard store.commit(.snippet) == .emptyKey, store.saves.count == 4,
              store.edits.drafts[.snippet]?.entry.text == signature
        else { throw Failure("Blank trigger emitted a save or lost the draft expansion") }
        store.edits.drafts[.snippet]?.entry.key = "insert QA signature"
        guard store.commit(.snippet) == nil, let snippet = store.entries.first,
              snippet.kind == .snippet, snippet.text == signature
        else { throw Failure("Snippet add lost multiline expansion") }
        store.edits.edit(snippet)
        store.edits.drafts[.snippet]?.entry.key = "   "
        guard store.commit(.snippet) == .emptyKey, store.entries == [snippet], store.saves.count == 5
        else { throw Failure("Invalid rename overwrote caller state") }
        store.edits.drafts[.snippet]?.entry.key = "署名を入れる"
        store.edits.drafts[.snippet]?.entry.text = "Gracias,\n\nQA Desk"
        guard store.commit(.snippet) == nil, let editedSnippet = store.entries.first,
              editedSnippet.id == snippet.id, editedSnippet.key == "署名を入れる",
              editedSnippet.text == "Gracias,\n\nQA Desk"
        else { throw Failure("Snippet edit lost Unicode key, identity or blank lines") }
        store.edits.remove(editedSnippet, onRemove: store.remove)
        guard store.entries.isEmpty, store.saves.count == 6,
              store.removals == [term.id, replacement.id, snippet.id]
        else { throw Failure("Wrong final callback totals") }
        print("snippet: empty and whitespace-only trigger rejected, multiline draft recovered, Unicode edit by stable ID, remove")

        store.edits.edit(editedSnippet)
        guard store.commit(.snippet) == .missingEntry, store.entries.isEmpty,
              store.edits.drafts[.snippet]?.entry == editedSnippet, store.saves.count == 6
        else { throw Failure("An externally removed entry could be recreated from a stale edit") }
        print("stale edit: missing entry does not reappear; draft remains")
    }
}
#endif
