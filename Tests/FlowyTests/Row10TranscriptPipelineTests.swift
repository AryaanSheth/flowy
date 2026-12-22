import XCTest
@testable import Flowy

final class Row10TranscriptPipelineTests: XCTestCase {
    @MainActor
    func testDefaultPolishCannotDropTheOpeningOrChangeASavedName() async {
        var config = AppConfig()
        config.ollamaEnabled = true
        config.vocabulary = ["McKenzie"]
        let pipeline = TranscriptPipeline(config: config, bundleID: nil)
        let raw = "I like the first option but please check with McKenzie before confirming the venue"
        var attempts = 0
        for candidate in ["Confirm the venue.", raw.replacingOccurrences(of: "McKenzie", with: "Kenzie")] {
            let result = await pipeline.finish(raw, current: { config }, polish: { _, _ in
                attempts += 1
                return candidate
            }, translate: nil)
            XCTAssertEqual(result?.text, raw)
            XCTAssertEqual(result?.original, raw)
        }
        XCTAssertEqual(attempts, 2)
    }

    func testPersonalSpellingsRespectWholeWordsReplacementsAndRawMode() {
        var config = AppConfig(dictionary: ["project lighthouse": "Project Beacon"], recognitionLocaleIdentifier: "en-US")
        config.vocabulary = ["McKenzie", "Flowy", "Project Lighthouse"]
        let phrase = "I like mckenzie, but flowy and flowyish differ from project lighthouse"
        XCTAssertEqual(TranscriptPipeline(config: config, bundleID: nil).local(phrase).text,
                       "I like McKenzie, but Flowy and flowyish differ from Project Beacon")
        config.selectedMode = .raw
        XCTAssertEqual(TranscriptPipeline(config: config, bundleID: nil).local(phrase).text, phrase)
    }

    private let noRequest: TranscriptPipeline.Processor = { _, _ in
        XCTFail("Unexpected optional request")
        throw CancellationError()
    }

    @MainActor
    private func run(_ pipeline: TranscriptPipeline, _ raw: String) async throws -> TranscriptResult {
        let result = await pipeline.finish(raw, current: { pipeline.config }, polish: noRequest, translate: noRequest)
        let value = try XCTUnwrap(result)
        XCTAssertEqual(value.original, raw)
        print("row10 \(value.mode.rawValue): \(raw.debugDescription) -> \(value.text.debugDescription)")
        return value
    }

    @MainActor
    func testRecordingSnapshotsModeVocabularyRulesAndPartialPreparation() async throws {
        var c = AppConfig(dictionary: ["by the way": "BTW"], recognitionLocaleIdentifier: "en-US")
        c.defaultMode = .raw
        c.appModes = ["com.example.Chat": .note, "com.example.Other": .message]
        c.selectedMode = .mail
        c.vocabulary = [" Quasar ", "quasar", " "]
        c.snippets = ["insert QA signature": "Regards,\nQA"]
        let session = RecordingSession(destination: .dictation, backend: .apple,
                                       pipeline: TranscriptPipeline(config: c, bundleID: "com.example.chat"))
        var active: RecordingSession? = session
        let locked = try XCTUnwrap(session.pipeline)
        XCTAssertEqual(locked.contextualStrings, ["Quasar"])
        c.selectedMode = nil
        c.dictionary.removeAll()
        c.vocabulary = []
        XCTAssertEqual(locked.contextualStrings, ["Quasar"])
        let speech = "quasar comma by the way very very useful"
        XCTAssertEqual(locked.partial(speech), "quasar, by the way very very useful")
        guard case .dictation(let raw)? = session.finish(.success(speech), active: &active) else {
            return XCTFail("Lost final")
        }
        let result = await locked.finish(raw, current: { c }, polish: noRequest, translate: noRequest)
        XCTAssertEqual(result, TranscriptResult(original: speech, text: "Quasar, BTW very very useful.", mode: .mail))
        print("locked mail: \(String(describing: result))")
        XCTAssertNil(session.finish(.success("late"), active: &active))
        for (app, mode, expected) in [
            ("com.example.CHAT", DictationMode.note, "• quasar,\n• very very useful"),
            ("com.example.Other", .message, "Quasar,\nvery very useful"),
            ("unknown", .raw, "quasar comma new line very very useful")
        ] {
            let next = try await run(TranscriptPipeline(config: c, bundleID: app), "quasar comma new line very very useful")
            XCTAssertEqual(next.mode, mode)
            XCTAssertEqual(next.text, expected)
        }
    }

    @MainActor
    func testLiteralExpansionLongestBoundaryRepeatedAndNoCrossPass() async throws {
        var c = AppConfig(dictionary: ["say": "insert QA signature", "insert qa signature": "wrong"],
                          recognitionLocaleIdentifier: "en", experimentalFeaturesEnabled: true,
                          translationEnabled: true, ollamaEnabled: true)
        c.snippets = ["insert QA": "short", "insert QA signature": "QA $1\\\ncomma insert QA", "sig": "sig sig"]
        let p = TranscriptPipeline(config: c, bundleID: nil)
        let output = try await run(p, "say INSERT   QA signature! sig sig éSig sig2 sig_id (sig) very very")
        XCTAssertEqual(output.text, "insert QA signature QA $1\\\ncomma insert QA! sig sig sig sig éSig sig2 sig_id (sig sig) very very")
        XCTAssertEqual(p.partial("insert QA signature"), "insert QA signature")
        c.selectedMode = .raw
        let raw = try await run(TranscriptPipeline(config: c, bundleID: nil), "sig comma sig")
        XCTAssertEqual(raw.text, raw.original)
    }

    @MainActor
    func testLocaleCorrectionsAndRepetition() async throws {
        for (locale, raw, expected) in [
            ("en-US", "Tuesday, scratch that, Thursday", "Thursday"),
            ("es_ES", "martes coma mejor dicho coma jueves punto", "jueves."),
            ("fr-FR", "mardi virgule pardon virgule jeudi point", "jeudi."),
            ("de-DE", "Dienstag Komma nein Komma Donnerstag Punkt", "Donnerstag."),
            ("en-US", "point point very very useful", "point point very very useful")
        ] {
            let value = try await run(TranscriptPipeline(config: AppConfig(recognitionLocaleIdentifier: locale),
                                                         bundleID: nil), raw)
            XCTAssertEqual(value.text, expected)
        }
    }

    @MainActor
    func testV7SpacingVariantsAndSpokenWinnerSurviveUnrelatedAutosave() async throws {
        let entries = ["team  alpha": "KEEP-DOUBLE", "team alpha": "OTHER-SINGLE", "ordinary": "OK"]
        let bytes = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 7, "dictionary": entries, "historySize": 13, "activeToneID": "formal"
        ])
        var upgraded = try JSONDecoder().decode(AppConfig.self, from: bytes).sanitized()
        XCTAssertEqual(upgraded.dictionary, entries)
        XCTAssertEqual(TranscriptPipeline(config: upgraded, bundleID: nil).local("team alpha").text, "KEEP-DOUBLE")

        upgraded.feedbackSoundsEnabled.toggle()
        let saved = try JSONEncoder.flowy.encode(upgraded.sanitized())
        let reloaded = try JSONDecoder().decode(AppConfig.self, from: saved).sanitized()
        XCTAssertFalse(reloaded.feedbackSoundsEnabled)
        XCTAssertEqual(reloaded.dictionary, entries)
        let session = RecordingSession(destination: .dictation, backend: reloaded.recognitionBackend,
                                       pipeline: TranscriptPipeline(config: reloaded, bundleID: nil))
        var active: RecordingSession? = session
        guard case .dictation(let raw)? = session.finish(.success("team alpha"), active: &active) else {
            return XCTFail("Lost final dictation after reload")
        }
        let result = try await run(XCTUnwrap(session.pipeline), raw)
        XCTAssertEqual(result, TranscriptResult(original: "team alpha", text: "KEEP-DOUBLE", mode: .legacy))
    }

    func testEqualLengthSpacingTieYieldsToLiteralSnippetWithoutRewritingItsBody() {
        var config = AppConfig(dictionary: ["two\twords": "TAB", "two words": "SPACE"])
        XCTAssertEqual(DictionaryRewriter.apply("two words", dictionary: config.dictionary), "TAB")
        config.snippets = ["two   words": "two words!"]
        let result = TranscriptPipeline(config: config, bundleID: nil).local("two words")
        XCTAssertTrue(result.usedSnippet)
        XCTAssertEqual(result.text, "two words!")
    }

    func testLegacyAndNewConfigRoundTrip() throws {
        let bytes = Data(#"{"schemaVersion":7,"dictionary":{"API":"API"},"activeToneID":"formal","ollamaEnabled":true,"historySize":9}"#.utf8)
        var c = try JSONDecoder().decode(AppConfig.self, from: bytes).sanitized()
        let legacy = TranscriptPipeline(config: c, bundleID: nil)
        XCTAssertEqual(legacy.mode, .legacy)
        XCTAssertEqual(legacy.prompt, TonePreset.builtIns.first { $0.id == "formal" }?.prompt)
        XCTAssertEqual(legacy.contextualStrings, [])
        XCTAssertEqual(legacy.local("api").text, "API")
        XCTAssertEqual(c.historySize, 9)
        c.selectedMode = .custom
        c.defaultMode = .note
        c.appModes = [" demo.App ": .mail]
        c.customInstruction = " uppercase "
        c.vocabulary = ["Quasar"]
        c.snippets = ["  Insert   QA ": "  QA\nTeam "]
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder.flowy.encode(c.sanitized()))
        XCTAssertEqual(decoded, c.sanitized())
        XCTAssertEqual(decoded.snippets["insert qa"], "  QA\nTeam ")
        XCTAssertEqual(decoded.appModes["demo.app"], .mail)
        XCTAssertEqual(decoded.customInstruction, "uppercase")
    }

    @MainActor
    func testCustomOptInEndpointAndUnavailableFallback() async throws {
        var c = AppConfig(recognitionLocaleIdentifier: "en")
        c.selectedMode = .custom
        c.customInstruction = "uppercase"
        let local = try await run(TranscriptPipeline(config: c, bundleID: nil), "very very useful")
        XCTAssertEqual(local.text, "VERY VERY USEFUL")
        c.customInstruction = "Use short sentences."
        let disabled = TranscriptPipeline(config: c, bundleID: nil)
        c.ollamaEnabled = true
        let stillDisabled = await disabled.finish("hello comma", current: { c }, polish: noRequest, translate: noRequest)
        XCTAssertEqual(stillDisabled?.text, "hello,")
        for bad in ["http://localhost.example", "http://localhost@remote", "http://127.0.0.1/other",
                    "https://remote.invalid", "http://remote@localhost:11434", "http://localhost?redirect"] {
            c.ollamaEndpoint = bad
            let p = TranscriptPipeline(config: c, bundleID: nil)
            XCTAssertNil(p.prompt)
            _ = try await run(p, "dummy")
        }
        c.ollamaEndpoint = "http://localhost:11434"
        c.translationEnabled = true
        c.experimentalFeaturesEnabled = true
        let p = TranscriptPipeline(config: c, bundleID: nil)
        var requests: [String] = []
        let value = await p.finish("hello comma", current: { c }, polish: { text, prompt in
            requests.append(prompt)
            XCTAssertEqual(text, "hello,")
            throw FlowyError.message("unavailable")
        }, translate: { _, target in requests.append(target); return "  " })
        XCTAssertEqual(requests, [c.customInstruction, "en"])
        XCTAssertEqual(value, TranscriptResult(original: "hello comma", text: "hello,", mode: .custom))
        c.ollamaEnabled = false
        c.translationEnabled = false
        let revoked = await p.finish("dummy", current: { c }, polish: noRequest, translate: noRequest)
        XCTAssertEqual(revoked?.text, "dummy")
    }

    @MainActor
    func testStalePolishCannotTranslateOrPublishAndLateTranslationCannotReplaceNext() async throws {
        var c = AppConfig(experimentalFeaturesEnabled: true, translationEnabled: true, ollamaEnabled: true)
        let p = TranscriptPipeline(config: c, bundleID: nil)
        var owner: AppConfig? = c
        let stale = await p.finish("old", current: { owner }, polish: { _, _ in
            owner = nil
            return "late"
        }, translate: noRequest)
        XCTAssertNil(stale)
        c.ollamaEnabled = false
        let translateOnly = TranscriptPipeline(config: c, bundleID: nil)
        var late: CheckedContinuation<String, Never>?
        let start = Date()
        let fallback = await translateOnly.finish("old", current: { c }, polish: noRequest, translate: { _, _ in
            await withCheckedContinuation { late = $0 }
        }, budget: 0.05)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(fallback?.text, "old")
        let next = await translateOnly.finish("next", current: { c }, polish: noRequest, translate: { _, _ in
            late?.resume(returning: "stale translation")
            return "fresh"
        })
        XCTAssertNotNil(late)
        XCTAssertEqual(next, TranscriptResult(original: "next", text: "fresh", mode: .legacy))
    }

    @MainActor
    func testCancelWhileProviderIgnoresCancellationDropsLateResult() async throws {
        let c = AppConfig(experimentalFeaturesEnabled: true, translationEnabled: true, ollamaEnabled: true)
        let pipeline = TranscriptPipeline(config: c, bundleID: nil)
        let started = expectation(description: "polish entered")
        var pending: CheckedContinuation<String, Never>?
        let task = Task {
            await pipeline.finish("cancel me", current: { c }, polish: { _, _ in
                await withCheckedContinuation { continuation in
                    pending = continuation
                    started.fulfill()
                }
            }, translate: noRequest)
        }
        await fulfillment(of: [started], timeout: 1)
        let continuation = try XCTUnwrap(pending)
        task.cancel()
        let result = await task.value
        continuation.resume(returning: "late")
        XCTAssertNil(result)
    }

    @MainActor
    func testPrivatePracticeHasNoPipelineAndOversizedInputStaysRecoverable() async throws {
        let c = AppConfig(ollamaEnabled: true)
        let p = TranscriptPipeline(config: c, bundleID: nil)
        let session = RecordingSession(destination: .practice, backend: .whisper, pipeline: p)
        var active: RecordingSession? = session
        XCTAssertNil(session.pipeline)
        XCTAssertEqual(session.finish(.success("hello comma"), active: &active), .preview("hello comma"))
        let raw = String(repeating: "a ", count: 20_000) + ", no wait, b"
        let large = await p.finish(raw, current: { c }, polish: noRequest, translate: noRequest)
        XCTAssertEqual(large?.text, raw)
        XCTAssertEqual(large?.original, raw)
    }

    func testReplacementOutputIsNeverAnotherTrigger() {
        XCTAssertEqual(DictionaryRewriter.apply("by the way, btw", dictionary: [
            "by the way": "BTW", "btw": "again"
        ]), "BTW, again")
    }
}
