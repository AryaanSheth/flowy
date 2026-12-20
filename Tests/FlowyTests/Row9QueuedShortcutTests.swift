import Carbon
import XCTest
@testable import Flowy

@MainActor
final class Row9QueuedShortcutTests: XCTestCase {
    private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testQueuedPracticeCannotStartOutsideOrInReopenedSetup() async throws {
        for reopen in [false, true] {
            let rig = Row9SetupRig()
            defer { rig.tearDown() }
            rig.send(.advance)
            let monitor = try HotkeyMonitor(hotkey: "Alt+Space", mode: .hold)
            var key: SetupSession? = rig.setup
            monitor.keySetup = { key }
            monitor.onSetupStart = { $0.start() }
            monitor.onStart = { XCTFail("Private press started ordinary capture") }
            monitor.onStop = { XCTFail("Discarded press released into another session") }
            let t = GetCurrentEventTime()
            monitor.handlePressed(at: t)
            monitor.handleReleased(at: t + 1)
            key = nil
            if reopen {
                rig.reopen(at: .practice)
                key = rig.setup
            }
            await drain()
            XCTAssertEqual(rig.starts, 0)
        }
    }

    func testFirstOutsideTapSurvivesStalePracticeLatchEvenBeforeDispatch() async throws {
        for mode in [HotkeyMode.hold, .toggle] {
            for drainFirst in [false, true] {
                let rig = Row9SetupRig()
                defer { rig.tearDown() }
                let monitor = try HotkeyMonitor(hotkey: "Ctrl+F8", mode: mode)
                var key: SetupSession? = rig.setup
                monitor.keySetup = { key }
                monitor.onSetupStart = { _ in XCTFail("Stale practice started") }
                var actions: [String] = []
                monitor.onStart = { actions.append("outside") }
                monitor.onStop = { actions.append("stop") }
                let t = GetCurrentEventTime()
                monitor.handlePressed(at: t)
                monitor.handleReleased(at: t + 0.1)
                key = nil
                if drainFirst { await drain() }
                monitor.handlePressed(at: t + 1)
                monitor.handleReleased(at: t + 1.1)
                await drain()
                XCTAssertEqual(actions, ["outside"], "\(mode), drainFirst=\(drainFirst)")
            }
        }
    }

    func testFocusLossAfterPracticeStartsStillAllowsHoldRelease() async throws {
        let rig = Row9SetupRig()
        defer { rig.tearDown() }
        rig.send(.advance)
        let monitor = try HotkeyMonitor(hotkey: "Alt+Space", mode: .hold)
        var key: SetupSession? = rig.setup
        monitor.keySetup = { key }
        monitor.onSetupStart = { $0.start() }
        monitor.onStop = { rig.stopRecording() }
        let t = GetCurrentEventTime()
        monitor.handlePressed(at: t)
        await drain()
        XCTAssertEqual(rig.status, .recording)
        key = nil
        monitor.handleReleased(at: t + 1)
        await drain()
        XCTAssertEqual(rig.status, .transcribing)
    }
}
