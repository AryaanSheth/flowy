import Carbon
import Foundation

final class HotkeyMonitor {
    var keySetup: () -> SetupSession? = { nil }
    var onSetupStart: ((SetupSession) -> Void)?
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?

    private var parsedHotkey: ParsedHotkey
    private(set) var mode: HotkeyMode
    private struct Registration {
        let id: UInt32
        let release: () -> Void
    }
    typealias Acquire = (UInt32, UInt32, EventHotKeyID) -> (() -> Void)?
    private let acquire: Acquire
    private var registrations: [UInt32: Registration] = [:]
    private var handlerRef: EventHandlerRef?
    private var held: (id: UInt32, generation: Int)?
    private var lastEventTime: TimeInterval = -.infinity
    private var processing = false
    private var startingFromKey = false
    private var tapLatched = false
    private var pressStartedAt: TimeInterval?
    private var gestureGeneration = 0
    private struct PendingStart {
        let setup: SetupSession?
    }
    private var pendingStart: PendingStart?

    private static var nextID: UInt32 = 1
    private let tapLatchThreshold: TimeInterval = 0.35
    private let signature = OSType(
        (UInt32(Character("F").asciiValue!) << 24)
            | (UInt32(Character("l").asciiValue!) << 16)
            | (UInt32(Character("w").asciiValue!) << 8)
            | UInt32(Character("y").asciiValue!)
    )

    var effectiveHotkey: String? {
        guard !registrations.isEmpty else { return nil }
        if parsedHotkey.commandOrControl, registrations.count == 1 {
            let command = registrations[parsedHotkey.carbonModifierVariants[0]] != nil
            return parsedHotkey.rawValue.split(separator: "+").map {
                ["cmdorctrl", "commandorcontrol"].contains($0.trimmingCharacters(in: .whitespaces).lowercased())
                    ? (command ? "Cmd" : "Ctrl") : String($0)
            }.joined(separator: "+")
        }
        return parsedHotkey.rawValue
    }

    init(hotkey: String, mode: HotkeyMode, acquire: @escaping Acquire = HotkeyMonitor.register) throws {
        parsedHotkey = try ParsedHotkey.parse(hotkey)
        self.mode = mode
        self.acquire = acquire
    }

    func update(hotkey: String, mode: HotkeyMode) throws {
        let candidate = try ParsedHotkey.parse(hotkey)
        var next: [UInt32: Registration] = [:]
        for modifiers in candidate.carbonModifierVariants {
            if candidate.keyCode == parsedHotkey.keyCode, let existing = registrations[modifiers] {
                next[modifiers] = existing
                continue
            }
            let id = Self.nextID
            Self.nextID &+= 1
            if let release = acquire(UInt32(candidate.keyCode), modifiers, EventHotKeyID(signature: signature, id: id)) {
                next[modifiers] = Registration(id: id, release: release)
            }
        }
        guard !next.isEmpty, registrations.isEmpty || next.count == candidate.carbonModifierVariants.count else {
            for (modifiers, acquired) in next where registrations[modifiers]?.id != acquired.id {
                acquired.release()
            }
            throw FlowyError.message("Could not register '\(hotkey)'. Choose another shortcut.")
        }
        for (modifiers, old) in registrations where next[modifiers]?.id != old.id {
            old.release()
        }
        registrations = next
        parsedHotkey = candidate
        self.mode = mode
        resetRecordingGesture()
    }

    func start() throws {
        guard handlerRef == nil else { return }

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]

        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else {
                    return noErr
                }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                return monitor.handle(event: event)
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )

        guard handlerStatus == noErr else {
            throw FlowyError.message("Could not install the global hotkey handler (\(handlerStatus)).")
        }

        do {
            try update(hotkey: parsedHotkey.rawValue, mode: mode)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        for registration in registrations.values { registration.release() }
        registrations.removeAll()

        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
        handlerRef = nil

        held = nil
        resetRecordingGesture()
    }

    func statusChanged(_ status: AppStatus) {
        processing = status == .transcribing
        if status != .recording || !startingFromKey { resetRecordingGesture() }
    }

    func resetRecordingGesture() {
        // Carbon may first deliver a previous gesture after this reset.
        lastEventTime = max(lastEventTime, GetCurrentEventTime())
        invalidateGesture()
    }

    private func invalidateGesture() {
        gestureGeneration &+= 1
        pendingStart = nil
        tapLatched = false
        pressStartedAt = nil
    }

    private static func register(key: UInt32, modifiers: UInt32, id: EventHotKeyID) -> (() -> Void)? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(key, modifiers, id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            FlowyLog.warn("Hotkey variant skipped: status=\(status) modifiers=\(modifiers)")
            return nil
        }
        return { UnregisterEventHotKey(ref) }
    }

    private func handle(event: EventRef) -> OSStatus {
        var hotkeyID = EventHotKeyID()
        let idStatus = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotkeyID
        )

        guard idStatus == noErr, hotkeyID.signature == signature else {
            return OSStatus(eventNotHandledErr)
        }

        let repeated = CopyEventCGEvent(event)?.takeRetainedValue().getIntegerValueField(.keyboardEventAutorepeat) ?? 0
        return receive(id: hotkeyID.id, kind: GetEventKind(event), at: GetEventTime(event), repeated: repeated != 0)
    }

    @discardableResult
    func receive(id: UInt32, kind: UInt32, at time: TimeInterval, repeated: Bool) -> OSStatus {
        guard registrations.values.contains(where: { $0.id == id }) else { return OSStatus(eventNotHandledErr) }
        switch kind {
        case UInt32(kEventHotKeyPressed):
            if !repeated { handlePressed(at: time, id: id) }
        case UInt32(kEventHotKeyReleased):
            handleReleased(at: time, id: id)
        default:
            return OSStatus(eventNotHandledErr)
        }
        return noErr
    }

    private func enqueue(start: Bool) {
        let generation = gestureGeneration
        let origin = start ? keySetup() : nil
        if start { pendingStart = PendingStart(setup: origin) }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.gestureGeneration == generation else { return }
            if start {
                self.pendingStart = nil
                guard origin === self.keySetup() else {
                    self.resetRecordingGesture()
                    return
                }
            }
            self.startingFromKey = start
            defer { self.startingFromKey = false }
            if !start {
                self.onStop?()
            } else if let origin {
                self.onSetupStart?(origin)
            } else {
                self.onStart?()
            }
        }
    }

    func handlePressed(at time: TimeInterval = GetCurrentEventTime(), id: UInt32 = 0) {
        guard time > lastEventTime else { return }
        // A fresh press can arrive before the stale start drains. Drop its latch
        // without advancing the terminal clock past the incoming Carbon event.
        if let pendingStart, pendingStart.setup !== keySetup() { invalidateGesture() }
        guard held?.generation != gestureGeneration else { return }
        lastEventTime = time
        held = (id, gestureGeneration)
        guard !processing else { return }

        if mode == .toggle {
            tapLatched.toggle()
            pressStartedAt = nil
            enqueue(start: tapLatched)
            return
        }

        if tapLatched {
            tapLatched = false
            pressStartedAt = nil
            enqueue(start: false)
            return
        }

        pressStartedAt = time
        enqueue(start: true)
    }

    func handleReleased(at time: TimeInterval = GetCurrentEventTime(), id: UInt32 = 0) {
        guard time >= lastEventTime, held?.id == id else { return }
        lastEventTime = time
        held = nil
        if let pendingStart, pendingStart.setup !== keySetup() { invalidateGesture() }

        guard mode == .hold, let started = pressStartedAt else { return }

        let elapsed = time - started
        pressStartedAt = nil

        if elapsed < tapLatchThreshold {
            tapLatched = true
        } else {
            enqueue(start: false)
        }
    }
}

private struct ParsedHotkey {
    var rawValue: String
    var commandOrControl = false
    var command = false
    var control = false
    var option = false
    var shift = false
    var keyCode: Int

    var carbonModifierVariants: [UInt32] {
        var base: UInt32 = 0
        if command { base |= UInt32(cmdKey) }
        if control { base |= UInt32(controlKey) }
        if option { base |= UInt32(optionKey) }
        if shift { base |= UInt32(shiftKey) }

        if commandOrControl {
            return [base | UInt32(cmdKey), base | UInt32(controlKey)]
        }

        return [base]
    }

    static func parse(_ raw: String) throws -> ParsedHotkey {
        let parts = raw
            .split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard let keyPart = parts.last else {
            throw FlowyError.message("Hotkey cannot be empty")
        }

        var hotkey = ParsedHotkey(rawValue: raw, keyCode: try keyCode(for: keyPart))
        for part in parts.dropLast() {
            switch part.lowercased() {
            case "cmdorctrl", "commandorcontrol":
                hotkey.commandOrControl = true
            case "cmd", "command", "meta":
                hotkey.command = true
            case "ctrl", "control":
                hotkey.control = true
            case "alt", "option", "opt":
                hotkey.option = true
            case "shift":
                hotkey.shift = true
            default:
                throw FlowyError.message("Unsupported hotkey modifier: \(part)")
            }
        }
        guard !hotkey.commandOrControl || (!hotkey.command && !hotkey.control) else {
            throw FlowyError.message("Choose Command or Control, or use CmdOrCtrl alone.")
        }
        return hotkey
    }

    private static func keyCode(for key: String) throws -> Int {
        let normalized = key.lowercased()
        if let code = keyCodes[normalized] {
            return code
        }
        if normalized.count == 1, let scalar = normalized.unicodeScalars.first {
            let char = Character(scalar)
            if let code = keyCodes[String(char)] {
                return code
            }
        }
        throw FlowyError.message("Unsupported hotkey key: \(key)")
    }

    private static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
        "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
        "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "space": kVK_Space,
        "return": kVK_Return,
        "enter": kVK_Return,
        "escape": kVK_Escape,
        "esc": kVK_Escape,
        "tab": kVK_Tab,
        "delete": kVK_Delete,
        "backspace": kVK_Delete,
        "left": kVK_LeftArrow,
        "right": kVK_RightArrow,
        "up": kVK_UpArrow,
        "down": kVK_DownArrow,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
        "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "f13": kVK_F13, "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16,
        "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19, "f20": kVK_F20,
    ]
}
