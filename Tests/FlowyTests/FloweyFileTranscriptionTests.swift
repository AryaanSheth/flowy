import AppKit
import XCTest
@testable import Flowy

final class FloweyFileTranscriptionTests: XCTestCase {
    func testDecodesKnownPCMAndReportsReadProgressWithoutEditingWAV() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("tone.wav")
        let input = try writeWAV(to: wav, sampleRate: 48_000, frames: 48_000) { frame, _ in
            frame < 24_000 ? 8192 : -8192
        }
        var percentages: [Int] = []
        let samples = try await FloweyFileAudio.read(wav) { percentages.append($0) }
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 64)
        guard samples.count > 12_000 else { return }
        XCTAssertEqual(samples[4_000], 0.25, accuracy: 0.005)
        XCTAssertEqual(samples[12_000], -0.25, accuracy: 0.005)
        XCTAssertGreaterThan(percentages.count, 2)
        XCTAssertEqual(percentages, Array(Set(percentages)).sorted())
        XCTAssertEqual(percentages.last, 100)
        XCTAssertEqual(try Data(contentsOf: wav), input)
    }

    func testStereoRightOnlyPCMReachesRecognitionAudio() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("right-only.wav")
        try writeWAV(to: wav, frames: 8_000, channels: 2) { _, channel in
            channel == 1 ? 16_384 : 0
        }
        let samples = try await FloweyFileAudio.read(wav) { _ in }
        XCTAssertEqual(samples.count, 8_000)
        XCTAssertEqual(try XCTUnwrap(samples.dropFirst(4_000).first), 0.25, accuracy: 0.0001)
    }

    func testStereoAlternatingChannelsSurviveResampling() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("alternating.wav")
        try writeWAV(to: wav, sampleRate: 48_000, frames: 48_000, channels: 2) { frame, channel in
            if frame < 24_000 { return channel == 0 ? 8_192 : 0 }
            return channel == 1 ? -16_384 : 0
        }
        let samples = try await FloweyFileAudio.read(wav) { _ in }
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 64)
        XCTAssertEqual(try XCTUnwrap(samples.dropFirst(4_000).first), 0.125, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(samples.dropFirst(12_000).first), -0.25, accuracy: 0.005)
    }

    func testRejectsMalformedTruncatedSilentAndResourceExcessBeforeInference() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("test.wav")
        try Data("not audio".utf8).write(to: wav)
        await assertReadError(.unsupported, wav)
        let valid = try writeWAV(to: wav, frames: 100) { _, _ in 8192 }
        try valid.dropLast(32).write(to: wav)
        await assertReadError(.unreadable, wav)
        try writeWAV(to: wav, frames: 100) { _, _ in 0 }
        await assertReadError(.noAudio, wav)
        try writeWAV(to: wav, frames: 100, channels: 3) { _, _ in 8192 }
        await assertReadError(.unsupported, wav)
        try writeWAV(to: wav, sampleRate: 8_000, frames: 4_800_001, sparse: true) { _, _ in 0 }
        await assertReadError(.tooLong, wav)
        let file = try FileHandle(forWritingTo: wav)
        try file.truncate(atOffset: 256_000_001)
        try file.close()
        await assertReadError(.tooLarge, wav)
    }

    @MainActor
    func testUnavailableWhisperAndMalformedInputCannotRevealAnOldTranscript() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("usable.wav")
        try writeWAV(to: wav, frames: 8_000) { _, _ in 8192 }
        let unavailable = FloweyFileTranscription(preparedWhisper: { nil })
        await unavailable.start(wav)?.value
        XCTAssertEqual(unavailable.state, .failed(name: "usable.wav", error: .modelNotReady))

        let job = FloweyFileTranscription { _ in "  Stub result only  " }
        await job.start(wav)?.value
        XCTAssertEqual(job.state, .result(name: "usable.wav", text: "Stub result only"))
        let broken = folder.appendingPathComponent("broken.wav")
        try Data("bad".utf8).write(to: broken)
        let next = try XCTUnwrap(job.start(broken))
        XCTAssertEqual(job.state, .reading(name: "broken.wav", percent: 0))
        await next.value
        XCTAssertEqual(job.state, .failed(name: "broken.wav", error: .unsupported))
        await job.start(wav)?.value
        XCTAssertEqual(job.state, .result(name: "usable.wav", text: "Stub result only"))
    }

    @MainActor
    func testRepeatedCancellationDrainsLateEngineResultsBeforeRetry() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("speech.wav")
        try writeWAV(to: wav, frames: 8_000) { _, _ in 8192 }
        for _ in 0..<2 {
            let entered = expectation(description: "Stub engine entered")
            var pending: CheckedContinuation<String, Never>?
            var calls = 0
            let job = FloweyFileTranscription { _ in
                calls += 1
                if calls > 1 { return "Fresh stub transcript" }
                return await withCheckedContinuation { continuation in
                    pending = continuation
                    entered.fulfill()
                }
            }
            let first = try XCTUnwrap(job.start(wav))
            await fulfillment(of: [entered], timeout: 3)
            let continuation = try XCTUnwrap(pending)
            XCTAssertEqual(job.state, .transcribing(name: "speech.wav"))
            job.cancel()
            job.cancel()
            XCTAssertEqual(job.state, .cancelling(name: "speech.wav"))
            XCTAssertNil(job.start(wav))
            continuation.resume(returning: "Stale stub transcript")
            await first.value
            XCTAssertEqual(job.state, .cancelled(name: "speech.wav"))
            await job.start(wav)?.value
            XCTAssertEqual(job.state, .result(name: "speech.wav", text: "Fresh stub transcript"))
            XCTAssertEqual(calls, 2)
        }
    }

    @MainActor
    func testCopyToPrivatePasteboardAndExportNeverReplaceAnyExistingFile() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let transcript = "Private transcript — résumé\n"
        XCTAssertTrue(FloweyFileTranscriptOutput.copy(transcript, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), transcript)
        let out = folder.appendingPathComponent("transcript.txt")
        try FloweyFileTranscriptOutput.export(transcript, to: out)
        XCTAssertEqual(try Data(contentsOf: out), Data(transcript.utf8))
        let wav = folder.appendingPathComponent("original.wav")
        let original = try writeWAV(to: wav, frames: 100) { _, _ in 8192 }
        let symlink = folder.appendingPathComponent("symlink.txt")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: wav)
        let hardLink = folder.appendingPathComponent("hardlink.txt")
        try FileManager.default.linkItem(at: wav, to: hardLink)
        for existing in [out, wav, symlink, hardLink] {
            XCTAssertThrowsError(try FloweyFileTranscriptOutput.export("overwrite", to: existing))
        }
        XCTAssertEqual(try Data(contentsOf: wav), original)
        XCTAssertEqual(try Data(contentsOf: out), Data(transcript.utf8))
    }

    private func assertReadError(
        _ expected: FloweyFileTranscriptionError, _ url: URL, line: UInt = #line
    ) async {
        do {
            _ = try await FloweyFileAudio.read(url) { _ in }
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? FloweyFileTranscriptionError, expected, line: line)
        }
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("row8-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    @discardableResult
    private func writeWAV(
        to url: URL, sampleRate: UInt32 = 16_000, frames: Int, channels: UInt16 = 1,
        sparse: Bool = false, sample: (Int, UInt16) -> Int16
    ) throws -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let pcmBytes = UInt32(frames) * UInt32(channels) * 2
        data.append(contentsOf: "RIFF".utf8)
        append(36 + pcmBytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(channels)
        append(sampleRate)
        append(sampleRate * UInt32(channels) * 2)
        append(channels * 2)
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(pcmBytes)
        if !sparse {
            for frame in 0..<frames {
                for channel in 0..<channels { append(sample(frame, channel)) }
            }
        }
        try data.write(to: url)
        if sparse {
            let file = try FileHandle(forWritingTo: url)
            try file.truncate(atOffset: UInt64(44 + pcmBytes))
            try file.close()
        }
        return data
    }
}
