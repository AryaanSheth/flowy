import AppKit
import AVFoundation
import XCTest
@testable import Flowy

final class SessionDeliveryTests: XCTestCase {
    @MainActor
    func testFreshAudioPreservesOpeningButSameAudioCanCorrectAName() async {
        let recorder = SpeechRecorder()
        var delivered: String?
        let id = recorder.begin(renew: { _ in XCTFail("Stopped") }) { delivered = try? $0.get() }
        recorder.receive("Ask Mariah", final: false, generation: id, times: 0..<1.1)
        recorder.receive("Ask Maya", final: false, generation: id, times: 0..<1.2)
        recorder.receive("if she likes the blue version, but not the orange one", final: false,
                         generation: id, times: 2..<6)
        recorder.stop()
        recorder.receive("if she likes the blue version, but not the orange one?", final: true,
                         generation: id, times: 2..<6.1)
        XCTAssertEqual(delivered, "Ask Maya if she likes the blue version, but not the orange one?")
    }

    @MainActor
    func testWindowOverlapKeepsOnlyOneCopyOfRepeatedPhrase() async {
        let recorder = SpeechRecorder()
        var delivered: String?
        let id = recorder.begin { delivered = try? $0.get() }
        recorder.receive("I was planning to meet everyone at the station", final: false, generation: id)
        recorder.receive("the station", final: false, generation: id)
        recorder.stop()
        recorder.receive("the station before the evening train leaves.", final: true, generation: id)
        XCTAssertEqual(delivered, "I was planning to meet everyone at the station before the evening train leaves.")
    }

    @MainActor
    func testOpeningSurvivesShortWindowResetAndLatePunctuation() async {
        let recorder = SpeechRecorder()
        var delivered: String?
        let id = recorder.begin(renew: { _ in XCTFail("Stopped") }) { delivered = try? $0.get() }
        recorder.receive("Tell Maya I like the first proposal but not the second", final: false, generation: id)
        recorder.receive("before", final: false, generation: id)
        recorder.stop()
        recorder.receive("before we sign it.", final: true, generation: id)
        XCTAssertEqual(delivered, "Tell Maya I like the first proposal but not the second before we sign it.")
    }

    @MainActor
    func testManualStopKeepsPartialWhenContinuousRecognizerReturnsEmptyFinal() async {
        let recorder = SpeechRecorder()
        var result: String?
        let generation = recorder.begin(renew: { _ in XCTFail("Must not restart after explicit stop") }) {
            result = try? $0.get()
        }
        recorder.receive("my remaining words", final: false, generation: generation)
        recorder.stop()
        recorder.receive("", final: true, generation: generation)
        XCTAssertEqual(result, "my remaining words")
    }

    @MainActor
    func testRecognitionBoundariesDoNotStopCaptureOrLosePriorSegments() async throws {
        let recorder = SpeechRecorder()
        var ids = [Int]()
        var results = [String]()
        let first = recorder.begin(renew: { ids.append($0) }) { result in
            results.append((try? result.get()) ?? "unexpected failure")
        }
        recorder.receive("One.", final: true, generation: first)
        let second = try XCTUnwrap(ids.last)
        recorder.receive("Duplicate", final: true, generation: first)
        recorder.receive("Two.", final: false, generation: second)
        recorder.receive("", final: false, generation: second, error: FlowyError.message("Interrupted"))
        let third = try XCTUnwrap(ids.last)
        XCTAssertNotEqual(third, second)
        recorder.receive("Three", final: false, generation: third)
        XCTAssertTrue(results.isEmpty)
        recorder.stop()
        recorder.receive("Three.", final: true, generation: third)
        recorder.expire(generation: third)
        XCTAssertEqual(results, ["One. Two. Three."])
    }

    @MainActor
    func testLongPausesAndCancellationCannotEndOrLeakIntoNextDictation() async {
        let recorder = SpeechRecorder()
        var current = 0
        var results = [String]()
        current = recorder.begin(renew: { current = $0 }) { _ in XCTFail("Unexpected completion") }
        recorder.receive("private", final: true, generation: current)
        for _ in 0..<6 {
            let old = current
            recorder.receive("", final: false, generation: old,
                             error: NSError(domain: "kAFAssistantErrorDomain", code: 1110))
            XCTAssertNotEqual(current, old)
        }
        recorder.cancel()
        let next = recorder.begin { results.append((try? $0.get()) ?? "") }
        recorder.receive("late", final: true, generation: current)
        recorder.receive("fresh", final: false, generation: next)
        recorder.stop()
        recorder.expire(generation: next)
        XCTAssertEqual(results, ["fresh"])
    }

    @MainActor
    func testRepeatedRecognizerFailureReturnsRecoverableTextWithoutSuccessfulDelivery() async {
        let recorder = SpeechRecorder()
        var current = 0
        var recovered: String?
        current = recorder.begin(renew: { current = $0 }) { result in
            guard case .failure(let error) = result else { return XCTFail("Unexpected automatic delivery") }
            recovered = (error as? SpeechRecorder.Interrupted)?.text
        }
        recorder.receive("keep these words", final: true, generation: current)
        for _ in 0..<3 {
            recorder.receive("", final: false, generation: current, error: FlowyError.message("Unavailable"))
        }
        XCTAssertEqual(recovered, "keep these words")
    }

    @MainActor
    func testRecognizerRollbackDoesNotEraseLongDictationAtStop() async {
        let recorder = SpeechRecorder()
        let first = "Yesterday we walked from the station to the harbor and counted the blue boats along the pier before going to lunch."
        let field = Field()
        let stream = StreamingInjector(field: field)
        var delivered = [String]()
        let id = recorder.begin { result in
            guard let text = try? result.get() else { return XCTFail("Expected recovered text") }
            delivered.append(text)
            XCTAssertEqual(stream.finish(text), .inserted)
        }
        stream.update(to: first)
        recorder.receive(first, final: false, generation: id)
        recorder.receive("Then we left", final: false, generation: id)
        recorder.stop()
        recorder.receive("Then we left.", final: true, generation: id)
        XCTAssertEqual(delivered, [first + " Then we left."])
        XCTAssertEqual(field.value as String, "🌿" + first + " Then we left.!")
    }

    func testWhisperFlushesTailAndRejectsChangedFormatAndSilence() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        channel.update(repeating: 0, count: 4800)
        let silence = try WhisperSamples(format: format)
        silence.append(buffer)
        XCTAssertTrue(try silence.finish().isEmpty)
        channel[4790] = 0.8
        let audio = try WhisperSamples(format: format)
        audio.append(buffer)
        let result = try audio.finish()
        XCTAssertEqual(result.count, 1600)
        XCTAssertTrue(result.suffix(16).contains { abs($0) > 0.01 })
        let different = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let changed = try WhisperSamples(format: different)
        changed.append(buffer)
        XCTAssertThrowsError(try changed.finish())
    }

    @MainActor
    func testFinalThenStopCannotCompleteNextRecordingAtOldDeadline() async throws {
        let recorder = SpeechRecorder()
        var results = [String]()
        let accept: (Result<String, Error>) -> Void = { results.append((try? $0.get()) ?? "error") }
        let a = recorder.begin(completion: accept)
        recorder.receive("A final", final: true, generation: a)
        recorder.stop()
        let b = recorder.begin(completion: accept)
        recorder.receive("B partial", final: false, generation: b)
        recorder.receive("A late", final: true, generation: a)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1600)) { continuation.resume() }
        }
        XCTAssertEqual(results, ["A final"])
        recorder.stop()
        recorder.stop()
        recorder.expire(generation: a)
        recorder.receive("B final", final: true, generation: b)
        recorder.receive("duplicate", final: true, generation: b)
        XCTAssertEqual(results, ["A final", "B final"])
    }

    @MainActor
    func testEmptyAppleFinalRejectsPhantomPartialBeforeTimeout() async {
        let recorder = SpeechRecorder()
        let session = RecordingSession(destination: .dictation, backend: .apple)
        var active: RecordingSession? = session
        var outcomes = [RecordingSession.Outcome]()
        let id = recorder.begin { result in
            if let outcome = session.finish(result, active: &active) { outcomes.append(outcome) }
        }
        recorder.receive("phantom", final: false, generation: id)
        recorder.stop()
        recorder.receive("", final: true, generation: id)
        recorder.expire(generation: id)
        XCTAssertEqual(outcomes.count, 1)
        guard case .failure? = outcomes.first else { return XCTFail("Unexpected delivery: \(outcomes)") }
    }

    @MainActor
    func testAppleFinalPreservesExactSpellingOfEquivalentUnicode() async {
        let recorder = SpeechRecorder()
        var payloads = [[UInt16]]()
        let id = recorder.begin { payloads.append(Array(((try? $0.get()) ?? "").utf16)) }
        recorder.receive("é", final: false, generation: id)
        recorder.stop()
        recorder.receive("e\u{301}", final: true, generation: id)
        XCTAssertEqual(payloads, [[101, 769]])
    }

    @MainActor
    func testBlankProvisionalsPreserveLastUsableSpeechOnEitherSideOfStop() async {
        let recorder = SpeechRecorder()
        let revision = " \tThe red notebook notebook\u{2003}\n"
        for blank in ["", " ", "\n", " \t ", "\u{00A0}\u{2003}\u{3000}", "\t\r\n\u{2028}\u{2029} "] {
            for draining in [false, true] {
                var results = [String]()
                let id = recorder.begin { results.append((try? $0.get()) ?? "error") }
                recorder.receive("The red notebook", final: false, generation: id)
                if draining { recorder.stop() }
                recorder.receive(revision, final: false, generation: id)
                recorder.receive(blank, final: false, generation: id)
                if !draining { recorder.stop() }
                XCTAssertTrue(results.isEmpty)
                recorder.expire(generation: id)
                XCTAssertEqual(results, [revision], "draining=\(draining), blank=\(blank.debugDescription)")
            }
        }
    }

    @MainActor
    func testDrainAcceptsTrailingSpeechAndExpiresOnlyOnce() async {
        let recorder = SpeechRecorder()
        var results = [String]()
        let id = recorder.begin { results.append((try? $0.get()) ?? "error") }
        recorder.receive("go", final: false, generation: id)
        recorder.stop()
        recorder.receive("go go", final: false, generation: id)
        XCTAssertEqual(results, [])
        recorder.expire(generation: id)
        recorder.expire(generation: id)
        recorder.receive("late", final: true, generation: id)
        XCTAssertEqual(results, ["go go"])
    }

    @MainActor
    func testShortFinalReplacesOnlyStreamedRangeIncludingUnicodeAndRepetitions() async {
        for final in ["blue garden", "silver river flows", "👩🏽‍💻\né echo echo"] {
            let field = Field()
            let stream = StreamingInjector(field: field)
            let long = String(repeating: "blue garden ", count: 10) + "silver river"
            stream.update(to: long)
            stream.update(to: long)
            stream.update(to: "blue garden")
            XCTAssertEqual(field.value as String, "🌿\(long)!")
            XCTAssertEqual(stream.finish(final), .inserted)
            XCTAssertEqual(field.value as String, "🌿\(final)!")
            XCTAssertEqual(field.writes, 2)
        }
    }

    @MainActor
    func testProofLossPermanentlyStopsStreamEvenWhenFocusReturns() async {
        for change in 0...2 {
            let field = Field()
            let stream = StreamingInjector(field: field)
            stream.update(to: "one")
            switch change {
            case 0: field.available = false
            case 1: field.selection.location = 0
            default: field.value.append("?")
            }
            stream.update(to: "two")
            field.available = true
            field.selection = NSRange(location: 5, length: 0)
            XCTAssertEqual(stream.finish("three"), .failed)
            XCTAssertEqual(field.value as String, change == 2 ? "🌿one!?" : "🌿one!")
            XCTAssertEqual(field.writes, 1)
        }
    }

    @MainActor
    func testSelectionMustBeSingularAndMatchAtCaptureAndBeforeWriting() async {
        let primary = NSRange(location: 2, length: 3)
        let other = NSRange(location: 5, length: 1)
        for ranges: [NSRange]? in [nil, [], [other], [primary, other]] {
            for atStart in [true, false] {
                let field = Field()
                if atStart { field.ranges = { ranges } }
                let stream = StreamingInjector(field: field)
                field.ranges = atStart ? { [primary] } : { ranges }
                XCTAssertEqual(stream.finish("echo echo"), .failed)
                XCTAssertEqual(field.writes, 0)
                XCTAssertEqual(field.value as String, "🌿old!")
            }
        }
    }

    @MainActor
    func testSecondarySelectionAfterPartialPreventsReselection() async {
        let field = Field()
        let stream = StreamingInjector(field: field)
        stream.update(to: "partial")
        let caret = field.selection
        field.ranges = { [caret, NSRange(location: 0, length: 2)] }
        XCTAssertEqual(stream.finish("echo echo"), .failed)
        XCTAssertEqual(field.selection, caret)
        XCTAssertEqual(field.value as String, "🌿partial!")
        XCTAssertEqual(field.writes, 1)
    }

    @MainActor
    func testUnconfirmedWriteIsNeverRetried() async {
        let field = Field()
        field.ignoreWrite = true
        let stream = StreamingInjector(field: field)
        stream.update(to: "hello")
        XCTAssertEqual(stream.finish("hello world"), .requested)
        XCTAssertEqual(field.writes, 1)
        XCTAssertEqual(field.value as String, "🌿old!")
    }

    @MainActor
    func testVerifiedDeliveryDoesNotOverwriteNewCopyOrRepeatFinal() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let field = Field()
        let output = TextOutput(field: field, board: board)
        board.clearContents()
        XCTAssertTrue(board.setString("user copy", forType: .string))
        XCTAssertEqual(output.deliver("The red notebook", mode: .typeAndClipboard), .insertedWithoutCopy)
        XCTAssertEqual(output.deliver("duplicate", mode: .type), .failed)
        XCTAssertEqual(field.value as String, "🌿The red notebook!")
        XCTAssertEqual(field.writes, 1)
        XCTAssertEqual(board.string(forType: .string), "user copy")
    }

    @MainActor
    func testMovedOrUnavailableFieldCanOnlyCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for range in [NSRange(location: 2, length: 3), NSRange(location: 1, length: 0),
                      NSRange(location: NSNotFound, length: 1)] {
            let field = Field()
            field.selection = range
            let output = TextOutput(field: field, board: board)
            if range.location == 2 {
                field.available = false
                output.checkDestination()
                field.available = true
            }
            XCTAssertEqual(output.deliver("The red notebook", mode: .type), .copied)
            XCTAssertEqual(field.value as String, "🌿old!")
            XCTAssertEqual(field.writes, 0)
            XCTAssertEqual(board.string(forType: .string), "The red notebook")
        }
        let missing = TextOutput(field: nil, board: board)
        board.clearContents()
        XCTAssertTrue(board.setString("newer", forType: .string))
        XCTAssertEqual(missing.deliver("recover", mode: .type), .failed)
        XCTAssertEqual(board.string(forType: .string), "newer")
    }

    @MainActor
    func testWriteAppliedWithoutReadbackReportsRequestedAndDoesNotRetry() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let field = Field()
        field.loseFocusOnWrite = true
        let output = TextOutput(field: field, board: board)
        output.update("one")
        field.available = true
        output.update("one two")
        XCTAssertEqual(output.deliver("one two three", mode: .type), .requested(copied: true))
        XCTAssertEqual(field.writes, 1)
        XCTAssertEqual(field.value as String, "🌿one!")
        XCTAssertEqual(board.string(forType: .string), "one two three")
    }

    @MainActor
    func testClipboardOnlyKeepsUncertainPartialWithAndWithoutNewCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for changed in [false, true] {
            let field = Field()
            field.loseFocusOnWrite = true
            let output = TextOutput(field: field, board: board)
            output.update("partial")
            field.available = true
            output.invalidate()
            if changed {
                board.clearContents()
                XCTAssertTrue(board.setString("new", forType: .string))
            }
            XCTAssertEqual(output.deliver("echo echo", mode: .clipboard), .requested(copied: !changed))
            XCTAssertEqual(field.writes, 1)
            XCTAssertEqual(field.value as String, "🌿partial!")
            XCTAssertEqual(board.string(forType: .string), changed ? "new" : "echo echo")
        }
        let untouched = Field()
        let output = TextOutput(field: untouched, board: board)
        XCTAssertEqual(output.deliver("copy only", mode: .clipboard), .copied)
        XCTAssertEqual(untouched.writes, 0)
        XCTAssertEqual(board.string(forType: .string), "copy only")
    }

    @MainActor
    func testClipboardChangedDuringCaptureIsPreserved() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = board.changeCount
        board.clearContents()
        XCTAssertTrue(board.setString("new copy", forType: .string))
        XCTAssertFalse(TextOutput.copyToClipboard("final", board: board, expected: original))
        XCTAssertEqual(board.string(forType: .string), "new copy")
        XCTAssertTrue(TextOutput.copyToClipboard("echo echo", board: board, expected: board.changeCount))
        XCTAssertEqual(board.string(forType: .string), "echo echo")
    }
}

@MainActor
private final class Field: EditableField {
    let value = NSMutableString(string: "🌿old!")
    var selection = NSRange(location: 2, length: 3)
    var available = true
    var ignoreWrite = false
    var loseFocusOnWrite = false
    var writes = 0
    var ranges: (() -> [NSRange]?)?

    func selectedRanges() -> [NSRange]? {
        if let ranges { return ranges() }
        return [selection]
    }

    func read() -> FieldState? {
        available ? FieldState(value: value as String, selection: selection) : nil
    }

    func select(_ range: NSRange) -> Bool {
        selection = range
        return true
    }

    func replaceSelection(_ text: String) -> Bool {
        writes += 1
        if loseFocusOnWrite { available = false }
        if !ignoreWrite {
            value.replaceCharacters(in: selection, with: text)
            selection = NSRange(location: selection.location + text.utf16.count, length: 0)
        }
        return true
    }
}
