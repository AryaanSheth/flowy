import Carbon
import SwiftUI

struct HotkeyRecorderView: NSViewRepresentable {
    @Binding var hotkey: String

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(frame: .zero)
        button.setButtonType(.momentaryPushIn)
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.target = button
        button.action = #selector(RecorderButton.toggleCapture)
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.combo = hotkey
        button.onHotkey = { hotkey = $0 }
    }
}

final class RecorderButton: NSButton {
    var onHotkey: ((String) -> Void)?
    var combo = "" { didSet { updateLabel() } }
    private(set) var isCapturing = false { didSet { updateLabel() } }

    private func updateLabel() {
        let keys = combo.split(separator: "+").map { key -> String in
            switch key.lowercased() {
            case "command", "cmd", "meta", "cmdorctrl", "commandorcontrol": return "⌘"
            case "option", "alt", "opt": return "⌥"
            case "control", "ctrl": return "⌃"
            case "shift": return "⇧"
            default: return String(key)
            }
        }
        title = isCapturing ? "Press keys · Esc cancels" : (combo.isEmpty ? "Record Shortcut" : keys.joined(separator: "  "))
        setAccessibilityLabel(isCapturing ? "Press a shortcut. Escape cancels." : "Edit recording shortcut: \(combo)")
        toolTip = isCapturing ? "Use at least one modifier key." : "Activate, then press the new shortcut."
    }

    @objc func toggleCapture() {
        if isCapturing {
            isCapturing = false
        } else if window?.makeFirstResponder(self) == true {
            isCapturing = true
        }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        isCapturing = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isCapturing else {
            super.keyDown(with: event)
            return
        }
        guard !event.isARepeat else { return }
        let modifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let flags = event.modifierFlags.intersection(modifiers)
        if event.keyCode == kVK_Escape && flags.isEmpty {
            cancelOperation(nil)
        } else if event.keyCode == kVK_Tab && flags.subtracting(.shift).isEmpty {
            isCapturing = false
            if flags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
        } else if let recorded = HotkeyString.from(event: event) {
            isCapturing = false
            combo = recorded
            onHotkey?(recorded)
        } else {
            NSSound.beep()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if isCapturing { isCapturing = false }
        else { super.cancelOperation(sender) }
    }
}

enum HotkeyString {
    static func from(event: NSEvent) -> String? {
        guard let key = keyName(for: event) else { return nil }

        var parts: [String] = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Record a specific modifier, not the CmdOrCtrl alias (two registrations).
        if flags.contains(.command) { parts.append("Cmd") }
        if flags.contains(.control) { parts.append("Ctrl") }
        if flags.contains(.option)  { parts.append("Alt") }
        if flags.contains(.shift)   { parts.append("Shift") }

        guard !parts.isEmpty else { return nil }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    private static func keyName(for event: NSEvent) -> String? {
        if let named = keyNames[Int(event.keyCode)] { return named }
        if let chars = event.charactersIgnoringModifiers, chars.count == 1 {
            let char = chars.uppercased()
            if char.rangeOfCharacter(from: CharacterSet.alphanumerics) != nil { return char }
        }
        return nil
    }

    private static let keyNames: [Int: String] = [
        kVK_Space: "Space",
        kVK_Return: "Return",
        kVK_Tab: "Tab",
        kVK_Escape: "Escape",
        kVK_Delete: "Delete",
        kVK_LeftArrow: "Left",
        kVK_RightArrow: "Right",
        kVK_UpArrow: "Up",
        kVK_DownArrow: "Down",
        kVK_F1: "F1",
        kVK_F2: "F2",
        kVK_F3: "F3",
        kVK_F4: "F4",
        kVK_F5: "F5",
        kVK_F6: "F6",
        kVK_F7: "F7",
        kVK_F8: "F8",
        kVK_F9: "F9",
        kVK_F10: "F10",
        kVK_F11: "F11",
        kVK_F12: "F12",
        kVK_F13: "F13",
        kVK_F14: "F14",
        kVK_F15: "F15",
        kVK_F16: "F16",
        kVK_F17: "F17",
        kVK_F18: "F18",
        kVK_F19: "F19",
        kVK_F20: "F20",
    ]
}
