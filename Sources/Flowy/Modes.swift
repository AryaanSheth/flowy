import Foundation

enum DictationMode: String, Codable, CaseIterable {
    case legacy, raw, message, mail, note, custom
}

struct TranscriptResult: Equatable {
    let original: String
    let text: String
    let mode: DictationMode
}

/// Immutable recognition/formatting inputs. Output authorization remains live in AppModel.
struct TranscriptPipeline {
    let mode: DictationMode
    let config: AppConfig
    let language: String
    private let phrases: SpokenPhrases

    init(config: AppConfig, bundleID: String?) {
        let snapshot = config.sanitized()
        self.config = snapshot
        var replacements = snapshot.dictionary
        for name in snapshot.vocabulary where name.contains(where: \.isUppercase) {
            let key = name.lowercased()
            if replacements[key] == nil { replacements[key] = name }
        }
        phrases = SpokenPhrases(dictionary: replacements, snippets: snapshot.snippets)
        mode = snapshot.selectedMode
            ?? bundleID.flatMap { snapshot.appModes[$0.lowercased()] }
            ?? snapshot.defaultMode
        let locale = snapshot.recognitionLocaleIdentifier ?? Locale.current.identifier
        language = String(locale.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }

    var contextualStrings: [String] {
        Array(config.vocabulary.lazy.filter { $0.utf8.count <= 256 }.prefix(100))
    }

    func partial(_ raw: String) -> String {
        guard mode != .raw, raw.utf8.count <= 32_768 else { return raw }
        // Never insert a provisional expansion while the recognizer can revise its trigger.
        return PunctuationRewriter.apply(raw, language: language).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func local(_ raw: String) -> (text: String, usedSnippet: Bool) {
        guard mode != .raw, raw.utf8.count <= 32_768 else { return (raw, false) }
        let corrected = AmendmentRewriter.apply(partial(raw), language: language)
        let expanded = phrases.expand(corrected)
        guard !expanded.usedSnippet, let first = expanded.text.first else { return expanded }
        let text = expanded.text
        switch mode {
        case .message:
            return (first.uppercased() + text.dropFirst(), false)
        case .mail:
            let ending = text.last.map { $0.isLetter || $0.isNumber } == true ? "." : ""
            return (first.uppercased() + text.dropFirst() + ending, false)
        case .note:
            let lines = text.components(separatedBy: "\n").map { line in
                line.isEmpty || line.hasPrefix("• ") ? line : "• " + line
            }
            return (lines.joined(separator: "\n"), false)
        case .custom:
            switch config.customInstruction.lowercased() {
            case "uppercase": return (text.uppercased(), false)
            case "lowercase": return (text.lowercased(), false)
            default: return expanded
            }
        case .legacy, .raw: return expanded
        }
    }

    var prompt: String? {
        guard config.ollamaEnabled, OllamaClient.loopback(config.ollamaEndpoint) != nil,
              !config.ollamaModel.lowercased().contains("cloud") else { return nil }
        switch mode {
        case .legacy:
            return LocalPolishResolver.prompt(ollamaEnabled: true, activeToneID: config.activeToneID,
                                              customTones: config.customTones, fallbackPrompt: config.ollamaPrompt)
        case .custom:
            let instruction = config.customInstruction
            guard !["", "uppercase", "lowercase"].contains(instruction.lowercased()),
                  instruction.utf8.count <= 4096 else { return nil }
            return instruction
        default: return nil
        }
    }

    typealias Processor = @MainActor (String, String) async throws -> String

    /// Nil live state means ownership was lost. A later opt-in cannot authorize
    /// an earlier recording, and revocation can still veto the frozen settings.
    @MainActor
    func finish(_ raw: String, current: () -> AppConfig?,
                polish: @escaping Processor, translate: Processor?,
                budget: TimeInterval = LocalPolishResolver.maxBlockingSeconds) async -> TranscriptResult? {
        guard let live = current(), !Task.isCancelled else { return nil }
        let prepared = local(raw)
        var text = prepared.text
        let optional = mode != .raw && !prepared.usedSnippet && raw.utf8.count <= 32_768
        if optional, let prompt, live.ollamaEnabled, live.ollamaEndpoint == config.ollamaEndpoint,
           live.ollamaModel == config.ollamaModel {
            let input = text
            let value = await Self.bounded(budget) { try await polish(input, prompt) }
            guard let now = current(), !Task.isCancelled else { return nil }
            if now.ollamaEnabled, let value, preservesContent(input, value) { text = value }
        }
        if optional, config.experimentalFeaturesEnabled, config.translationEnabled,
           let now = current(), now.experimentalFeaturesEnabled, now.translationEnabled, let translate {
            let input = text
            let value = await Self.bounded(budget) { try await translate(input, config.translationTargetLanguage) }
            guard let latest = current(), !Task.isCancelled else { return nil }
            if latest.experimentalFeaturesEnabled, latest.translationEnabled, let value { text = value }
        }
        guard current() != nil, !Task.isCancelled else { return nil }
        return TranscriptResult(original: raw, text: text, mode: mode)
    }

    private func preservesContent(_ input: String, _ output: String) -> Bool {
        guard mode == .legacy, config.activeToneID == nil,
              config.ollamaPrompt == AppConfig.defaultOllamaPrompt else { return true }
        let words = input.split(whereSeparator: \.isWhitespace)
        if words.count >= 12, output.split(whereSeparator: \.isWhitespace).count * 2 < words.count {
            return false
        }
        for term in contextualStrings where input.localizedCaseInsensitiveContains(term) {
            if !output.localizedCaseInsensitiveContains(term) { return false }
        }
        return true
    }

    /// A task group would wait for a noncooperative provider even after timeout.
    /// The first event closes this per-call stream; late values have no consumer.
    @MainActor
    private static func bounded(_ seconds: TimeInterval,
                                operation: @escaping @MainActor () async throws -> String) async -> String? {
        let (events, sink) = AsyncStream<String>.makeStream()
        let worker = Task {
            defer { sink.finish() }
            guard !Task.isCancelled, let value = try? await operation(),
                  value.utf8.count <= 65_536 else { return }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { sink.yield(trimmed) }
        }
        let timer = Task {
            let delay = max(0, min(seconds, LocalPolishResolver.maxBlockingSeconds))
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            sink.finish()
        }
        defer { timer.cancel(); worker.cancel(); sink.finish() }
        for await result in events { return result }
        return nil
    }
}
