import Foundation

// A same-login notification is public and forgeable. It can only enable a
// menu item. Never prompt, activate, inspect a field or capture on receipt.
enum CLIRecordingRequest {
    static let name = Notification.Name("com.flowy.app.reviewRecording.v1")
    static let stopName = Notification.Name("com.flowy.app.reviewRecordingStop.v1")

    static func make(now: Date = Date(), stopping: Bool = false) -> Notification {
        Notification(name: stopping ? stopName : name, object: String(milliseconds(now)))
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    static func permits(_ config: AppConfig, permissions: PermissionState) -> Bool {
        config.recognitionBackend == .apple && config.outputMode == .clipboard &&
        config.avoidSecureTextFields && !config.ollamaEnabled && !config.translationEnabled &&
        permissions.recordingBlock(for: .apple) == nil
    }

    static func owns(_ observed: RecordingSession?, recording: RecordingSession?) -> Bool {
        guard let observed else { return false }
        return observed === recording && observed.destination == .dictation
    }

    @MainActor
    final class Inbox {
        private let now: () -> Date
        private let expectedName: Notification.Name
        private var highWater: Int64
        private var pending: Int64?
        private var reviewing = false

        init(expectedName: Notification.Name = CLIRecordingRequest.name, now: @escaping () -> Date = { Date() }) {
            self.now = now
            self.expectedName = expectedName
            highWater = milliseconds(now())
        }

        private func fresh(_ stamp: Int64) -> Bool {
            let current = milliseconds(now())
            return stamp <= current && stamp > current - 30_000
        }

        var available: Bool { !reviewing && pending.map(fresh) == true }

        func receive(_ note: Notification, eligible: @autoclosure () -> Bool) {
            guard note.name == expectedName, note.userInfo == nil, let raw = note.object as? String,
                  raw.utf8.count == 13, let stamp = Int64(raw), String(stamp) == raw,
                  stamp > highWater, fresh(stamp) else { return }
            highWater = stamp
            guard !reviewing, !available, eligible() else { return }
            pending = stamp
        }

        func invalidate() {
            pending = nil
            highWater = max(highWater, milliseconds(now()))
        }

        // runModal pumps the event loop. A whole unrelated session can begin
        // and end before the answer comes back, even if we're idle again.
        func review(ready: () -> Bool, confirm: () -> Bool, start: () -> Void) {
            guard !reviewing, let stamp = pending else { return }
            reviewing = true
            defer { reviewing = false; invalidate() }
            guard fresh(stamp), ready(), confirm(), pending == stamp,
                  ready(), pending == stamp, fresh(stamp) else { return }
            invalidate()
            start()
        }
    }
}
