import Foundation

struct FieldState: Equatable {
    let value: String
    let selection: NSRange

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selection == rhs.selection && lhs.value.utf16.elementsEqual(rhs.value.utf16)
    }
}

@MainActor
protocol EditableField {
    func read() -> FieldState?
    func selectedRanges() -> [NSRange]?
    func select(_ range: NSRange) -> Bool
    func replaceSelection(_ text: String) -> Bool
}

private extension EditableField {
    func verifiedState() -> FieldState? {
        guard let state = read(), selectedRanges() == [state.selection] else { return nil }
        return state
    }
}

enum EditResult { case inserted, requested, failed }

@MainActor
final class StreamingInjector {
    private let field: EditableField
    private var expected: FieldState?
    private var terminal: EditResult?
    private var committed = ""
    private let maxLiveRollbackCharacters = 48

    init(field: EditableField) {
        self.field = field
        expected = field.verifiedState()
    }

    func invalidate() {
        if terminal == nil { terminal = .failed }
        expected = nil
    }

    func checkDestination() {
        guard terminal == nil else { return }
        if expected == nil || field.verifiedState() != expected { invalidate() }
    }

    func update(to target: String) {
        guard terminal == nil, !target.isEmpty else { return }
        var next = target
        let old = Array(committed)
        let new = Array(target)

        var common = 0
        let limit = min(old.count, new.count)
        while common < limit && old[common] == new[common] { common += 1 }

        let deletions = old.count - common
        if StreamingContinuationPlanner.isUnsafeRollback(
            deletions: deletions,
            oldCount: old.count,
            newCount: new.count,
            commonPrefix: common,
            maxLiveRollbackCharacters: maxLiveRollbackCharacters
        ) {
            let continuation = StreamingContinuationPlanner.continuationText(
                committed: committed,
                resetTarget: target,
                maxLiveRollbackCharacters: maxLiveRollbackCharacters
            )
            next = committed + (continuation ?? "")
        }
        let result = replace(with: next)
        if result != .inserted { terminal = result }
    }

    func finish(_ text: String, allowEdit: Bool = true) -> EditResult {
        if let terminal { return terminal }
        let result: EditResult = allowEdit ? replace(with: text) : .failed
        terminal = result
        expected = nil
        return result
    }

    private func replace(with text: String) -> EditResult {
        guard !text.isEmpty, let before = expected else { return .failed }
        if text.utf16.elementsEqual(committed.utf16) {
            return field.verifiedState() == before ? .inserted : .failed
        }
        var range = before.selection
        if !committed.isEmpty {
            let length = committed.utf16.count
            guard range.location >= length else { return .failed }
            range = NSRange(location: range.location - length, length: length)
        }
        let units = before.value.utf16
        guard range.location >= 0, range.length >= 0, range.location <= units.count,
              range.length <= units.count - range.location,
              let start = units.index(units.startIndex, offsetBy: range.location).samePosition(in: before.value),
              let end = units.index(start, offsetBy: range.length).samePosition(in: before.value) else { return .failed }
        let after = FieldState(
            value: before.value.replacingCharacters(in: start..<end, with: text),
            selection: NSRange(location: range.location + text.utf16.count, length: 0)
        )
        guard field.verifiedState() == before else { return .failed }
        if range != before.selection {
            guard field.select(range),
                  field.verifiedState() == FieldState(value: before.value, selection: range) else { return .failed }
        }
        guard field.replaceSelection(text), field.verifiedState() == after else { return .requested }
        expected = after
        committed = text
        return .inserted
    }
}

enum StreamingContinuationPlanner {
    static func isUnsafeRollback(
        deletions: Int,
        oldCount: Int,
        newCount: Int,
        commonPrefix: Int,
        maxLiveRollbackCharacters: Int
    ) -> Bool {
        guard deletions > maxLiveRollbackCharacters else { return false }

        let oldIsLong = oldCount > maxLiveRollbackCharacters * 2
        let lostMostOfTypedText = newCount < oldCount - maxLiveRollbackCharacters
        let weakSharedPrefix = commonPrefix < min(24, oldCount / 4)

        return oldIsLong && (lostMostOfTypedText || weakSharedPrefix)
    }

    static func continuationText(
        committed: String,
        resetTarget: String,
        maxLiveRollbackCharacters: Int
    ) -> String? {
        let target = resetTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }

        let committedLower = committed.lowercased()
        let targetLower = target.lowercased()
        let committedTokens = wordTokens(in: committed)
        let targetTokens = wordTokens(in: target)

        if committedLower.hasPrefix(targetLower) {
            return nil
        }

        guard !targetTokens.isEmpty else { return nil }

        if containsWordSequence(
            committedTokens.map(\.normalized),
            targetTokens.map(\.normalized)
        ) {
            return nil
        }

        guard Array(targetLower).count < Array(committedLower).count - maxLiveRollbackCharacters else {
            return nil
        }

        guard let overlap = suffixPrefixOverlap(committedTokens, targetTokens) else {
            return nil
        }

        let minimumOverlap = min(5, max(2, targetTokens.count / 4))
        guard overlap.wordCount >= minimumOverlap else {
            return nil
        }

        let tail = String(target[overlap.targetEndIndex...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return nil }

        return separator(beforeAppending: tail, to: committed) + tail
    }

    private struct WordToken {
        let normalized: String
        let endIndex: String.Index
    }

    private struct WordOverlap {
        let wordCount: Int
        let targetEndIndex: String.Index
    }

    private static func wordTokens(in text: String) -> [WordToken] {
        var tokens: [WordToken] = []
        var current = ""
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            if isWordCharacter(character) {
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(WordToken(normalized: current.lowercased(), endIndex: index))
                current = ""
            }
            index = text.index(after: index)
        }

        if !current.isEmpty {
            tokens.append(WordToken(normalized: current.lowercased(), endIndex: text.endIndex))
        }

        return tokens
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    private static func containsWordSequence(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }

        for start in 0...(haystack.count - needle.count) {
            var matches = true
            for offset in 0..<needle.count where haystack[start + offset] != needle[offset] {
                matches = false
                break
            }
            if matches { return true }
        }

        return false
    }

    private static func suffixPrefixOverlap(_ lhs: [WordToken], _ rhs: [WordToken]) -> WordOverlap? {
        guard !lhs.isEmpty, !rhs.isEmpty else { return nil }

        let maxOverlap = min(lhs.count, rhs.count, 40)
        guard maxOverlap > 0 else { return nil }

        for length in stride(from: maxOverlap, through: 1, by: -1) {
            let leftStart = lhs.count - length
            var matches = true
            for i in 0..<length where lhs[leftStart + i].normalized != rhs[i].normalized {
                matches = false
                break
            }
            if matches {
                return WordOverlap(wordCount: length, targetEndIndex: rhs[length - 1].endIndex)
            }
        }

        return nil
    }

    private static func separator(beforeAppending tail: String, to committed: String) -> String {
        guard let last = committed.unicodeScalars.last else { return "" }
        guard let first = tail.unicodeScalars.first else { return "" }

        if CharacterSet.whitespacesAndNewlines.contains(last) {
            return ""
        }
        if CharacterSet.punctuationCharacters.contains(first) {
            return ""
        }
        return " "
    }
}
