import AVFoundation
import XCTest
@testable import Flowy

private final class SyntheticInput: MeetingInput {
    let format: AVAudioFormat
    private var append: ((AVAudioPCMBuffer) -> Void)?
    private(set) var interrupted: (() -> Void)?
    private(set) var stops = 0

    init() throws {
        format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    }

    func start(onLevel: ((Double) -> Void)?, interrupted: @escaping () -> Void,
               append: @escaping (AVAudioPCMBuffer) -> Void) throws {
        self.append = append
        self.interrupted = interrupted
    }

    func send(_ level: Float, frames: AVAudioFrameCount = 1600) throws {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        data[0].update(repeating: level, count: Int(frames))
        append?(buffer)
    }

    func stop() {
        stops += 1
        append = nil
    }
}

final class LocalMeetingTests: XCTestCase {
    func testIncompleteFolderAndInvalidMergesFailBeforeModelLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            _ = try await LocalWorkspaceModel.prepare(folder: folder)
            XCTFail("An empty folder cannot be prepared")
        } catch {
            XCTAssertTrue(error is CocoaError || error is FloweyFileTranscriptionError)
        }
        for name in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name + ".mlmodelc"),
                                                    withIntermediateDirectories: false)
        }
        try Data(#"{"tokenizer_class":"WhisperTokenizer"}"#.utf8)
            .write(to: folder.appendingPathComponent("tokenizer_config.json"))
        try Data(#"{"model":{"merges":[["unpaired"]]}}"#.utf8)
            .write(to: folder.appendingPathComponent("tokenizer.json"))
        do {
            _ = try await LocalWorkspaceModel.prepare(folder: folder)
            XCTFail("A malformed tokenizer must not reach the model loader")
        } catch {
            XCTAssertEqual(error as? FloweyFileTranscriptionError, .modelNotReady)
        }
    }

    @MainActor
    func testConsentDenialAndLateAuthorizationNeverOpenInput() async throws {
        var requests = 0
        let requested = expectation(description: "Pending synthetic authorization")
        var permission: CheckedContinuation<Bool, Never>?
        let meeting = LocalMeeting(available: { true }, authorize: {
            requests += 1
            if requests == 1 { return false }
            return await withCheckedContinuation { permission = $0; requested.fulfill() }
        }, makeInput: {
            XCTFail("Input opened without active consent")
            return try SyntheticInput()
        }, recognize: { _ in XCTFail("Unapproved audio"); return "" })
        XCTAssertNil(meeting.start(consented: false))
        XCTAssertEqual(requests, 0)
        await meeting.start(consented: true)?.value
        guard case .failed = meeting.phase else { return XCTFail("Expected denial") }
        meeting.discard()
        let pending = try XCTUnwrap(meeting.start(consented: true))
        await fulfillment(of: [requested], timeout: 3)
        meeting.discard()
        try XCTUnwrap(permission).resume(returning: true)
        await pending.value
        XCTAssertEqual(meeting.phase, .ready)
        let cancelled = try XCTUnwrap(meeting.start(consented: true))
        meeting.discard()
        await cancelled.value
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testPauseResumeReviewAndOptionalExcerpts() async throws {
        let input = try SyntheticInput()
        var samples = [Float]()
        let transcript = "First point. Second point. Third point. Fourth point. Last point."
        let meeting = LocalMeeting(available: { true }, authorize: { true }, makeInput: { input }) {
            samples = $0
            return transcript
        }
        await meeting.start(consented: true)?.value
        XCTAssertEqual(meeting.phase, .recording)
        XCTAssertNil(meeting.start(consented: true))
        try input.send(0.25)
        let previous = input.interrupted
        meeting.suspend()
        XCTAssertEqual(meeting.phase, .paused)
        XCTAssertEqual(input.stops, 1)
        try input.send(1)
        await meeting.start(consented: true)?.value
        previous?()
        await Task.yield()
        try input.send(-0.5)
        await meeting.end()?.value
        XCTAssertEqual(input.stops, 2)
        XCTAssertEqual(samples, Array(repeating: 0.25, count: 1600) + Array(repeating: -0.5, count: 1600))
        XCTAssertEqual(meeting.phase, .transcript(transcript))
        XCTAssertNil(meeting.summary)
        meeting.summarize()
        XCTAssertEqual(meeting.summary, "• First point.\n• Third point.\n• Last point.")
        meeting.discard()
        XCTAssertNil(meeting.summary)
        XCTAssertEqual(meeting.phase, .ready)
    }

    @MainActor
    func testDiscardDuringCaptureAndDrainingRecognition() async throws {
        let input = try SyntheticInput()
        let entered = expectation(description: "Synthetic recognition entered")
        var pending: CheckedContinuation<String, Never>?
        let meeting = LocalMeeting(available: { true }, authorize: { true }, makeInput: { input }) { samples in
            XCTAssertEqual(samples.count, 1600)
            XCTAssertEqual(samples.first, -0.5)
            return await withCheckedContinuation { pending = $0; entered.fulfill() }
        }
        await meeting.start(consented: true)?.value
        try input.send(1)
        meeting.discard()
        XCTAssertEqual(input.stops, 1)
        await meeting.start(consented: true)?.value
        try input.send(-0.5)
        let job = try XCTUnwrap(meeting.end())
        await fulfillment(of: [entered], timeout: 3)
        meeting.discard()
        XCTAssertEqual(meeting.phase, .cancelling)
        XCTAssertNil(meeting.start(consented: true))
        try XCTUnwrap(pending).resume(returning: "late")
        await job.value
        XCTAssertEqual(meeting.phase, .ready)
    }

    @MainActor
    func testSampleLimitAutomaticallyStopsAndExcludesOverflow() async throws {
        let input = try SyntheticInput()
        let ended = expectation(description: "Automatic end")
        let meeting = LocalMeeting(available: { true }, authorize: { true }, makeInput: { input }) { samples in
            XCTAssertEqual(input.stops, 1)
            XCTAssertEqual(samples.count, 9_600_000)
            XCTAssertEqual(samples.last, 0.25)
            ended.fulfill()
            return "fixture"
        }
        await meeting.start(consented: true)?.value
        for _ in 0..<600 { try input.send(0.25, frames: 16_000) }
        try input.send(1)
        await fulfillment(of: [ended], timeout: 5)
    }
}
