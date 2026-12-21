import XCTest
@testable import Flowy

final class Row11CLIRecordingTests: XCTestCase {
    @MainActor
    func testOnlyExactCommandCanSubmitAndOnlyConfirmationStartsOnce() {
        var time = Date().addingTimeInterval(-1)
        let inbox = CLIRecordingRequest.Inbox(now: { time })
        var requests = [Notification]()
        var starts = 0
        for args in [["record", "stop", "--yes"], ["record", "start"], ["record", "--yes"],
                     ["--state-dir", "/unused", "record"], ["stop"]] {
            XCTAssertEqual(LocalCLI.run(args, post: { requests.append($0) }), 2)
        }
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(LocalCLI.run(["record"], post: { requests.append($0) }), 0)
        XCTAssertEqual(requests.count, 1)
        guard let request = requests.first else { return }
        time = Date()
        inbox.receive(request, eligible: true)
        XCTAssertTrue(inbox.available)
        inbox.review(ready: { true }, confirm: {
            XCTAssertEqual(starts, 0)
            inbox.review(ready: { true }, confirm: { true }, start: { starts += 1 })
            return true
        }, start: { starts += 1 })
        XCTAssertEqual(starts, 1)
        inbox.receive(request, eligible: true)
        inbox.review(ready: { true }, confirm: { true }, start: { starts += 1 })
        XCTAssertEqual(starts, 1)
    }

    @MainActor
    func testStopCanOnlyConfirmTheSameCLISessionOnce() {
        let cli = RecordingSession(destination: .dictation, backend: .apple)
        let another = RecordingSession(destination: .dictation, backend: .apple)
        let practice = RecordingSession(destination: .practice, backend: .apple)
        var active: RecordingSession? = cli
        var owned: RecordingSession? = cli
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let start = CLIRecordingRequest.Inbox(now: { time })
        let stop = CLIRecordingRequest.Inbox(expectedName: CLIRecordingRequest.stopName, now: { time })
        let ready = { CLIRecordingRequest.owns(owned, recording: active) }
        var stopped = 0

        time.addTimeInterval(1)
        let stale = CLIRecordingRequest.make(now: time, stopping: true)
        stop.receive(CLIRecordingRequest.make(now: time), eligible: ready())
        start.receive(stale, eligible: true)
        XCTAssertFalse(stop.available)
        XCTAssertFalse(start.available)

        stop.receive(stale, eligible: ready())
        stop.review(ready: ready, confirm: {
            active = another
            return true
        }, start: { stopped += 1 })
        XCTAssertEqual(stopped, 0)
        stop.receive(stale, eligible: true)
        XCTAssertFalse(stop.available)
        XCTAssertFalse(ready())
        active = practice
        owned = practice
        XCTAssertFalse(ready())
        owned = nil
        active = nil
        XCTAssertFalse(ready())

        owned = cli
        active = cli
        time.addTimeInterval(1)
        let fresh = CLIRecordingRequest.make(now: time, stopping: true)
        stop.receive(fresh, eligible: ready())
        stop.review(ready: ready, confirm: { true }, start: { stopped += 1 })
        stop.receive(fresh, eligible: ready())
        stop.review(ready: ready, confirm: { true }, start: { stopped += 1 })
        XCTAssertEqual(stopped, 1)
    }

    @MainActor
    func testCLIStopCommandPostsOnlyToTheStopChannel() throws {
        var notices = [Notification]()
        XCTAssertEqual(LocalCLI.run(["record", "stop"], post: { notices.append($0) }), 0)
        let request = try XCTUnwrap(notices.first)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(request.name, CLIRecordingRequest.stopName)
    }

    @MainActor
    func testRejectsMalformedFutureExpiredBusyAndPriorLaunch() {
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let inbox = CLIRecordingRequest.Inbox(now: { time })
        let old = CLIRecordingRequest.make(now: time)
        time.addTimeInterval(31)
        let valid = CLIRecordingRequest.make(now: time)
        for note in [old, CLIRecordingRequest.make(now: time.addingTimeInterval(-30)),
                     CLIRecordingRequest.make(now: time.addingTimeInterval(1)),
                     Notification(name: .init("other"), object: valid.object),
                     Notification(name: valid.name, object: valid.object, userInfo: ["start": true]),
                     Notification(name: valid.name, object: "1800000031000\n"),
                     Notification(name: valid.name, object: 42)] {
            inbox.receive(note, eligible: true)
            XCTAssertFalse(inbox.available)
        }
        inbox.receive(valid, eligible: false)
        inbox.receive(valid, eligible: true)
        XCTAssertFalse(inbox.available)
        let restarted = CLIRecordingRequest.Inbox(now: { time })
        restarted.receive(valid, eligible: true)
        XCTAssertFalse(restarted.available)
    }

    @MainActor
    func testReviewCannotOutliveConsentOrSession() {
        enum Change: CaseIterable { case cancel, unavailable, revoked, expired, interveningCapture }
        for change in Change.allCases {
            var time = Date(timeIntervalSince1970: 1_800_000_000)
            let inbox = CLIRecordingRequest.Inbox(now: { time })
            time.addTimeInterval(1)
            let request = CLIRecordingRequest.make(now: time)
            inbox.receive(request, eligible: true)
            var ready = change != .unavailable
            var prompted = false
            inbox.review(ready: { ready }, confirm: {
                prompted = true
                time.addTimeInterval(1)
                inbox.receive(CLIRecordingRequest.make(now: time), eligible: true)
                if change == .revoked { ready = false }
                if change == .expired { time.addTimeInterval(29) }
                if change == .interveningCapture { inbox.invalidate() }
                return change != .cancel
            }, start: { XCTFail("Started after \(change)") })
            XCTAssertEqual(prompted, change != .unavailable)
            inbox.receive(request, eligible: true)
            XCTAssertFalse(inbox.available)
        }
    }

    func testNoInjectionDownloadsProvidersOrMissingAccess() {
        let allowed = PermissionState(speechAuthorized: true, microphoneAuthorized: true)
        let safe = AppConfig(outputMode: .clipboard)
        XCTAssertTrue(CLIRecordingRequest.permits(safe, permissions: allowed))
        for denied in [PermissionState(speechAuthorized: true), PermissionState(microphoneAuthorized: true)] {
            XCTAssertFalse(CLIRecordingRequest.permits(safe, permissions: denied))
        }
        for unsafe in [AppConfig(outputMode: .type), AppConfig(outputMode: .typeAndClipboard),
                       AppConfig(recognitionBackend: .whisper, outputMode: .clipboard),
                       AppConfig(outputMode: .clipboard, avoidSecureTextFields: false),
                       AppConfig(outputMode: .clipboard, translationEnabled: true),
                       AppConfig(outputMode: .clipboard, ollamaEnabled: true)] {
            XCTAssertFalse(CLIRecordingRequest.permits(unsafe, permissions: allowed))
        }
    }
}
