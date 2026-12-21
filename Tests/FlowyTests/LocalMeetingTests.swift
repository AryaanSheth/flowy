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

    @MainActor
    func testPairedMeetingKeepsEachSourceWithItsOwnAudioAcrossPause() async throws {
        let a = MeetingDevice(device: AudioInputDevice(uid: "fixture-a", name: "Input A"), id: 101)
        let b = MeetingDevice(device: AudioInputDevice(uid: "fixture-b", name: "Input B"), id: 102)
        let pair = try XCTUnwrap(MeetingPair(a, b))
        let inputA = try SyntheticInput()
        let inputB = try SyntheticInput()
        let inputs = [a.device.uid: inputA, b.device.uid: inputB]
        let meeting = LocalMeeting(available: { true }, authorize: { true }, makeInput: {
            XCTFail("A paired session must not fall back to the default input")
            return try SyntheticInput()
        }, devices: { [b, a] }, openDevice: { try XCTUnwrap(inputs[$0]) }) { samples in
            if samples == Array(repeating: Float(0.25), count: 1600) + Array(repeating: Float(0.5), count: 1600) {
                return "Alpha."
            }
            if samples == Array(repeating: Float(-0.25), count: 1600) + Array(repeating: Float(-0.5), count: 1600) {
                return "Beta."
            }
            XCTFail("A source received mixed or missing audio")
            return ""
        }
        await meeting.start(consented: true, pair: pair)?.value
        try inputA.send(0.25)
        try inputB.send(-0.25)
        meeting.suspend()
        try inputA.send(1)
        try inputB.send(1)
        await meeting.start(consented: true)?.value
        try inputA.send(0.5)
        try inputB.send(-0.5)
        await meeting.end()?.value
        XCTAssertEqual(meeting.phase, .transcript("A · Input A\nAlpha.\n\nB · Input B\nBeta."))
    }

    @MainActor
    func testMissingPairedInputDoesNotRecordFromRemainingInput() async throws {
        let a = MeetingDevice(device: AudioInputDevice(uid: "fixture-a", name: "Input A"), id: 101)
        let b = MeetingDevice(device: AudioInputDevice(uid: "fixture-b", name: "Input B"), id: 102)
        let pair = try XCTUnwrap(MeetingPair(a, b))
        let meeting = LocalMeeting(available: { true }, authorize: { true }, makeInput: {
            XCTFail("The default input must not take over after a device goes away")
            return try SyntheticInput()
        }, devices: { [a] }, openDevice: { _ in
            XCTFail("Both inputs must still be present before opening either")
            return try SyntheticInput()
        }) { _ in
            XCTFail("Audio was processed after losing a selected device")
            return ""
        }
        await meeting.start(consented: true, pair: pair)?.value
        guard case .failed = meeting.phase else { return XCTFail("Missing source must not be reported as recording") }
    }

    @MainActor
    func testPairedInputLossBeforePauseOrEndDiscardsBothTracks() async throws {
        let a = MeetingDevice(device: AudioInputDevice(uid: "fixture-a", name: "Input A"), id: 101)
        let b = MeetingDevice(device: AudioInputDevice(uid: "fixture-b", name: "Input B"), id: 102)
        let pair = try XCTUnwrap(MeetingPair(a, b))
        for lostSource in [0, 1] {
            for pauseFirst in [false, true] {
                let inputs = [try SyntheticInput(), try SyntheticInput()]
                let byUID = [a.device.uid: inputs[0], b.device.uid: inputs[1]]
                let meeting = LocalMeeting(available: { true }, authorize: { true },
                    devices: { [a, b] }, openDevice: { try XCTUnwrap(byUID[$0]) }) { _ in
                        XCTFail("No affected audio may reach recognition")
                        return "Unexpected transcript"
                    }
                await meeting.start(consented: true, pair: pair)?.value
                try inputs[0].send(0.25)
                try inputs[1].send(-0.25)
                let reportLoss = try XCTUnwrap(inputs[lostSource].interrupted)
                reportLoss()
                if pauseFirst { meeting.suspend() }
                let review = meeting.end()
                XCTAssertNil(review, "Input \(lostSource), pause first: \(pauseFirst)")
                await review?.value
                if case .failed = meeting.phase {} else {
                    XCTFail("Input \(lostSource), pause first: \(pauseFirst) must fail without a transcript")
                }
                XCTAssertEqual(inputs.map(\.stops), [1, 1])
                XCTAssertNil(meeting.summary)
            }
        }
    }

    @MainActor
    func testPairedReviewDistinguishesMissingBuffersFromSilence() async throws {
        let a = MeetingDevice(device: AudioInputDevice(uid: "fixture-a", name: "Input A"), id: 101)
        let b = MeetingDevice(device: AudioInputDevice(uid: "fixture-b", name: "Input B"), id: 102)
        let pair = try XCTUnwrap(MeetingPair(a, b))
        for secondInputDeliversSilence in [false, true] {
            let first = try SyntheticInput()
            let second = try SyntheticInput()
            let inputs = [a.device.uid: first, b.device.uid: second]
            var transcriptionCount = 0
            let meeting = LocalMeeting(available: { true }, authorize: { true },
                devices: { [a, b] }, openDevice: { try XCTUnwrap(inputs[$0]) }) { _ in
                    transcriptionCount += 1
                    return "Alpha."
                }
            await meeting.start(consented: true, pair: pair)?.value
            try first.send(0.25)
            if secondInputDeliversSilence { try second.send(0) }
            await meeting.end()?.value
            if secondInputDeliversSilence {
                XCTAssertEqual(meeting.phase, .transcript("A · Input A\nAlpha.\n\nB · Input B\nNo speech transcribed."))
                XCTAssertEqual(transcriptionCount, 1)
            } else {
                if case .failed = meeting.phase {} else { XCTFail("Missing source was offered for review") }
                XCTAssertEqual(transcriptionCount, 0)
            }
        }
    }
}
