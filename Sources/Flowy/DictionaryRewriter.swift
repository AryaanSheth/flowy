import Foundation

enum DictionaryRewriter {
    static func cleaned(_ entries: [String: String], literal: Bool = false) -> [String: String] {
        var result: [String: String] = [:]
        for (key, text) in entries.sorted(by: { $0.key < $1.key }) {
            // Internal spacing distinguishes persisted v7 keys, even when they sound alike.
            let phrase = literal ? spokenKey(key).lowercased()
                                 : key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, !literal || !value.isEmpty else { continue }
            result[phrase] = literal ? text : value
        }
        return result
    }

    fileprivate static func spokenKey(_ key: String) -> String {
        key.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func apply(_ text: String, dictionary: [String: String]) -> String {
        SpokenPhrases(dictionary: cleaned(dictionary), snippets: [:]).expand(text).text
    }
}

/// Walk only the source characters. At each boundary keep the longest complete
/// match; an explicit snippet wins a tie and its body is never interpreted.
struct SpokenPhrases {
    private final class Node {
        var children: [String: Node] = [:]
        var output: (key: String, text: String, snippet: Bool)?

        func child(for key: String) -> Node {
            if let child = children[key] { return child }
            let node = Node()
            children[key] = node
            return node
        }
    }
    private let root = Node()

    init(dictionary: [String: String], snippets: [String: String]) {
        for (entries, snippet) in [(dictionary, false), (snippets, true)] {
            for (key, value) in entries where !value.isEmpty {
                let phrase = DictionaryRewriter.spokenKey(key)
                guard !phrase.isEmpty, phrase.utf8.count <= 256 else { continue }
                var node = root
                for character in phrase {
                    node = node.child(for: String(character))
                }
                // v7 tried longer stored keys first, then lexicographically smaller keys.
                if !snippet, let prior = node.output?.key,
                   prior.count > key.count || (prior.count == key.count && prior < key) { continue }
                node.output = (key, value, snippet)
            }
        }
    }

    func expand(_ input: String) -> (text: String, usedSnippet: Bool) {
        guard !root.children.isEmpty, input.utf8.count <= 32_768 else { return (input, false) }
        let chars = Array(input)
        func word(_ i: Int) -> Bool {
            guard chars.indices.contains(i) else { return false }
            return chars[i].isLetter || chars[i].isNumber || chars[i] == "_"
        }
        var result = ""
        var usedSnippet = false
        var start = 0
        while start < chars.count {
            var match: (end: Int, text: String, snippet: Bool)?
            if !word(start - 1) {
                var node = root
                var i = start
                while i < chars.count {
                    let space = chars[i].isWhitespace
                    let key = space ? " " : chars[i].lowercased()
                    guard let child = node.children[key] else { break }
                    node = child
                    i += 1
                    if space {
                        while i < chars.count && chars[i].isWhitespace { i += 1 }
                    }
                    if let output = node.output, !word(i) {
                        match = (i, output.text, output.snippet)
                    }
                }
            }
            if let match {
                guard match.text.utf8.count <= 65_536 - result.utf8.count else { return (input, false) }
                result += match.text
                usedSnippet = usedSnippet || match.snippet
                start = match.end
            } else {
                result.append(chars[start])
                guard result.utf8.count <= 65_536 else { return (input, false) }
                start += 1
            }
        }
        return (result, usedSnippet)
    }
}
