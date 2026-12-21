import Carbon
import SwiftUI
import XCTest
@testable import Flowy

@MainActor
final class Row7RecordingHotkeyTests: XCTestCase {
    func testRecordingWaveIsFlatForSilenceAndStaysInsideTheMeterAtPeak() {
        for size in [CGSize(width: 24, height: 10), CGSize(width: 64, height: 20)] {
            let rect = CGRect(origin: CGPoint(x: 7, y: 13), size: size)
            func bounds(_ level: Double) -> CGRect {
                FloweyDesign.Wave(level: level).path(in: rect).boundingRect
            }
            for level in [0.0, -1, .nan, .infinity] {
                XCTAssertEqual(bounds(level).height, 0)
                XCTAssertEqual(bounds(level).midY, rect.midY)
            }
            XCTAssertGreaterThan(bounds(0.2).height, 0)
            XCTAssertGreaterThan(bounds(1).height, bounds(0.2).height)
            XCTAssertEqual(bounds(2), bounds(1))
            XCTAssertTrue(rect.contains(bounds(1).insetBy(dx: -1, dy: -1)))
        }
    }

    private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testFirstTapAfterNonKeyStopSurvivesMissingRelease() async throws {
        for lost in [false, true] {
            let monitor = try HotkeyMonitor(hotkey: "Alt+Space", mode: .hold)
            var actions: [String] = []
            monitor.onStart = { actions.append("start") }
            monitor.onStop = { actions.append("stop") }
            monitor.handlePressed()
            monitor.handlePressed()
            if !lost { monitor.handleReleased() }
            await drain()
            XCTAssertEqual(actions, ["start"])
            monitor.resetRecordingGesture()
            monitor.handlePressed()
            monitor.handleReleased()
            await drain()
            XCTAssertEqual(actions, ["start", "start"], "lost=\(lost)")
        }
    }

    func testHoldToggleAndTapLatchStopOnlyOnce() async throws {
        for (mode, duration) in [(HotkeyMode.hold, 0.6), (.hold, 0.1), (.toggle, 0.6)] {
            let monitor = try HotkeyMonitor(hotkey: "Ctrl+F8", mode: mode)
            var actions: [String] = []
            monitor.onStart = { [weak monitor] in
                actions.append("start")
                monitor?.statusChanged(.recording)
            }
            monitor.onStop = { [weak monitor] in
                actions.append("stop")
                monitor?.statusChanged(.transcribing)
            }
            let base = GetCurrentEventTime()
            monitor.handlePressed(at: base + 1)
            monitor.handlePressed(at: base + 1.05)
            await drain()
            monitor.handleReleased(at: base + 1 + duration)
            monitor.handleReleased(at: base + 1.9)
            await drain()
            if mode == .toggle || duration == 0.1 {
                XCTAssertEqual(actions, ["start"])
                monitor.handlePressed(at: base + 2)
                monitor.handleReleased(at: base + 2.1)
                monitor.handlePressed(at: base + 2.2)
                await drain()
            }
            XCTAssertEqual(actions, ["start", "stop"])
            monitor.handlePressed(at: base + 3)
            monitor.statusChanged(.idle)
            await drain()
            XCTAssertEqual(actions, ["start", "stop"])
            monitor.handlePressed(at: base + 4)
            await drain()
            XCTAssertEqual(actions, ["start", "stop", "start"])
        }
    }

    func testDelayedTapCannotCrossCompletionCancellationOrMenuStartButFreshTapWorks() async throws {
        let boundaries: [(AppStatus, AppStatus)] = [
            (.transcribing, .idle), (.recording, .idle), (.idle, .recording)
        ]
        for mode in [HotkeyMode.hold, .toggle] {
            for (before, after) in boundaries {
                var id: UInt32 = 0
                let monitor = try HotkeyMonitor(hotkey: "Ctrl+F8", mode: mode) { _, _, key in
                    id = key.id
                    return {}
                }
                try monitor.update(hotkey: "Ctrl+F8", mode: mode)
                defer { monitor.stop() }
                var actions: [String] = []
                monitor.onStart = { actions.append("start") }
                monitor.onStop = { actions.append("stop") }
                func tap(_ down: EventTime, _ up: EventTime) {
                    monitor.receive(id: id, kind: UInt32(kEventHotKeyPressed), at: down, repeated: false)
                    monitor.receive(id: id, kind: UInt32(kEventHotKeyReleased), at: up, repeated: false)
                }

                monitor.statusChanged(before)
                let down = GetCurrentEventTime()
                let up = GetCurrentEventTime()
                monitor.statusChanged(after)
                tap(down, up)
                await drain()
                XCTAssertEqual(actions, [], "\(mode) \(before) → \(after)")
                tap(GetCurrentEventTime(), GetCurrentEventTime())
                await drain()
                XCTAssertEqual(actions, ["start"], "\(mode) \(before) → \(after)")
            }
        }
    }

    func testCancelInvalidatesQueuedReleaseAndOldEventsDoNotStopRestart() async throws {
        var id: UInt32 = 0
        let monitor = try HotkeyMonitor(hotkey: "Ctrl+F8", mode: .hold) { _, _, key in
            id = key.id
            return {}
        }
        try monitor.update(hotkey: "Ctrl+F8", mode: .hold)
        defer { monitor.stop() }
        var actions: [String] = []
        monitor.onStart = { actions.append("start") }
        monitor.onStop = { actions.append("stop") }
        let down = UInt32(kEventHotKeyPressed), up = UInt32(kEventHotKeyReleased)
        let base = GetCurrentEventTime()
        monitor.receive(id: id, kind: down, at: base + 1, repeated: false)
        await drain()
        monitor.receive(id: id, kind: up, at: base + 2, repeated: false)
        monitor.statusChanged(.idle)
        monitor.receive(id: id, kind: down, at: base + 2.1, repeated: true)
        monitor.receive(id: id, kind: UInt32(kEventRawKeyRepeat), at: base + 2.2, repeated: false)
        await drain()
        XCTAssertEqual(actions, ["start"])
        monitor.receive(id: id, kind: down, at: base + 3, repeated: false)
        monitor.receive(id: id, kind: up, at: base + 2.9, repeated: false)
        monitor.receive(id: id, kind: up, at: base + 4, repeated: false)
        await drain()
        XCTAssertEqual(actions, ["start", "start", "stop"])
    }

    func testPermissionDenialDoesNotLatchOrConsumeNextPress() async throws {
        let monitor = try HotkeyMonitor(hotkey: "Ctrl+F8", mode: .toggle)
        var permissions = PermissionState()
        var blocks: [String] = []
        var starts = 0
        monitor.onStart = { [weak monitor] in
            if let reason = permissions.recordingBlock(for: .apple) {
                blocks.append(reason)
                monitor?.resetRecordingGesture()
            } else {
                starts += 1
            }
        }
        monitor.handlePressed()
        await drain()
        permissions.microphoneAuthorized = true
        XCTAssertNil(permissions.recordingBlock(for: .whisper))
        monitor.handlePressed()
        await drain()
        permissions.speechAuthorized = true
        monitor.handlePressed()
        await drain()
        XCTAssertEqual(blocks, ["Microphone access is not authorized.", "Speech Recognition is not authorized."])
        XCTAssertEqual(starts, 1)
    }

    func testRejectedReplacementKeepsLiveBindingAndSuccessRetiresOldEvents() async throws {
        var live = Set<UInt32>()
        var remaining = 1
        let monitor = try HotkeyMonitor(hotkey: "Alt+Space", mode: .hold) { _, _, key in
            guard remaining > 0 else { return nil }
            remaining -= 1
            live.insert(key.id)
            return { live.remove(key.id) }
        }
        try monitor.update(hotkey: "Alt+Space", mode: .hold)
        let old = try XCTUnwrap(live.first)
        let base = GetCurrentEventTime()
        for rejected in ["Bogus+Space", "Ctrl++F8", "Ctrl+F8"] {
            XCTAssertThrowsError(try monitor.update(hotkey: rejected, mode: .toggle))
        }
        remaining = 1
        XCTAssertThrowsError(try monitor.update(hotkey: "CmdOrCtrl+F8", mode: .toggle))
        XCTAssertEqual(live, [old])
        XCTAssertEqual(monitor.effectiveHotkey, "Alt+Space")
        var actions: [String] = []
        monitor.onStart = { actions.append("start") }
        monitor.onStop = { actions.append("stop") }
        monitor.receive(id: old, kind: UInt32(kEventHotKeyPressed), at: base, repeated: false)
        monitor.receive(id: old, kind: UInt32(kEventHotKeyReleased), at: base + 1, repeated: false)
        await drain()
        XCTAssertEqual(actions, ["start", "stop"])
        monitor.handlePressed(at: base + 3)
        remaining = 1
        try monitor.update(hotkey: "Ctrl+F8", mode: .toggle)
        try monitor.update(hotkey: "Control+F8", mode: .toggle)
        XCTAssertFalse(live.contains(old))
        XCTAssertEqual(live.count, 1)
        monitor.receive(id: old, kind: UInt32(kEventHotKeyPressed), at: base + 4, repeated: false)
        await drain()
        XCTAssertEqual(actions, ["start", "stop"])
        monitor.receive(id: try XCTUnwrap(live.first), kind: UInt32(kEventHotKeyPressed), at: base + 5, repeated: false)
        await drain()
        XCTAssertEqual(actions, ["start", "stop", "start"])
        monitor.stop()
        XCTAssertTrue(live.isEmpty)
    }

    func testHUDLabelsDistinguishReadbackRequestCopyAndFailure() async {
        let cases: [(RecordingHUD, LocalizedStringKey, String?)] = [
            (.starting, "Starting…", nil), (.listening, "Listening", nil), (.processing, "Transcribing", nil),
            (.delivery(.inserted), "Inserted", nil),
            (.delivery(.insertedWithoutCopy), "Inserted", "Clipboard copy unconfirmed."),
            (.delivery(.requested(copied: true)), "Insertion requested", "Check the field before pasting. Final text copied."),
            (.delivery(.requested(copied: false)), "Insertion requested", "Check the field before pasting. Open History → Latest recording."),
            (.delivery(.copied), "Copied", "Check the original field before pasting."),
            (.delivery(.failed), "Couldn’t deliver", "Check the field. Open History → Latest recording."),
            (.cancelled(checkField: true), "Cancelled", "Check the original field for partial text."),
            (.cancelled(checkField: false), "Cancelled", nil),
            (.preview, "Practice complete", "Private preview only."),
            (.blocked("Microphone access is not authorized."), "Recording didn’t start", "Microphone access is not authorized."),
            (.recognitionFailed, "No transcript", "Check the microphone and the Flowy menu for details.")
        ]
        for (state, label, detail) in cases {
            XCTAssertEqual(state.title, label)
            XCTAssertEqual(state.detail, detail)
            XCTAssertEqual(state.terminal, ![.starting, .listening, .processing].contains(state))
        }
    }
}
