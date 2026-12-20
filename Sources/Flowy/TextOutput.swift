import AppKit
import ApplicationServices

@MainActor
final class TextOutput {
    private let board: NSPasteboard
    private let changeCount: Int
    private let stream: StreamingInjector?
    private var delivered = false

    init(field: @autoclosure () throws -> EditableField?, board: NSPasteboard = .general) rethrows {
        self.board = board
        changeCount = board.changeCount
        stream = try field().map(StreamingInjector.init)
    }

    func update(_ text: String) {
        guard !delivered else { return }
        stream?.update(to: text)
    }

    func checkDestination() {
        stream?.checkDestination()
    }

    func invalidate() {
        stream?.invalidate()
    }

    enum Outcome: Equatable {
        case inserted
        case insertedWithoutCopy
        case requested(copied: Bool)
        case copied
        case failed
    }

    func deliver(_ text: String, mode: OutputMode) -> Outcome {
        guard !delivered, !text.isEmpty, !Task.isCancelled else { return .failed }
        delivered = true
        let edit = stream?.finish(text, allowEdit: mode != .clipboard)
        if edit == .inserted, mode == .type { return .inserted }
        let copied = Self.copyToClipboard(text, board: board, expected: changeCount)
        switch edit {
        case .inserted: return copied ? .inserted : .insertedWithoutCopy
        case .requested: return .requested(copied: copied)
        case .failed, nil: return copied ? .copied : .failed
        }
    }

    @discardableResult
    static func copyToClipboard(_ text: String, board: NSPasteboard = .general, expected: Int? = nil) -> Bool {
        if let expected, board.changeCount != expected { return false }
        let ownership = board.clearContents()
        guard board.changeCount == ownership, board.setString(text, forType: .string),
              board.string(forType: .string)?.utf16.elementsEqual(text.utf16) == true else { return false }
        return board.changeCount == ownership
    }

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
struct FocusedField: EditableField {
    private let app: NSRunningApplication
    private let element: AXUIElement
    private let window: AXUIElement

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ source: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(source, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func capture(app: NSRunningApplication?, avoidSecure: Bool, insert: Bool) throws -> Self? {
        guard AXIsProcessTrusted(),
              let focused = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return nil }
        if attribute(focused, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            if avoidSecure { throw FlowyError.message("Flowy is disabled in secure text fields.") }
            return nil
        }
        guard insert, let app, app.bundleIdentifier != nil, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let window = element(focused, kAXWindowAttribute) else { return nil }
        return Self(app: app, element: focused, window: window)
    }

    private func settable(_ name: String) -> Bool {
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success && writable.boolValue
    }

    private var ownsFocus: Bool {
        var pid: pid_t = 0
        guard AXIsProcessTrusted(), !app.isTerminated,
              NSWorkspace.shared.frontmostApplication == app,
              AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier,
              let focused = Self.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
              CFEqual(focused, element),
              let currentWindow = Self.element(element, kAXWindowAttribute), CFEqual(currentWindow, window),
              let focusedWindow = Self.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              CFEqual(focusedWindow, window),
              Self.attribute(element, kAXEnabledAttribute) as? Bool == true,
              let role = Self.attribute(element, kAXRoleAttribute) as? String,
              role == kAXTextFieldRole || role == kAXTextAreaRole else { return false }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        switch status {
        case .success:
            guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return false }
        case .attributeUnsupported, .noValue:
            guard role == kAXTextAreaRole else { return false }
        default: return false
        }
        return settable(kAXSelectedTextAttribute)
    }

    private static func decodeRange(_ raw: CFTypeRef) -> NSRange? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func read() -> FieldState? {
        guard ownsFocus, let value = Self.attribute(element, kAXValueAttribute) as? String,
              let raw = Self.attribute(element, kAXSelectedTextRangeAttribute),
              let range = Self.decodeRange(raw) else { return nil }
        return FieldState(value: value, selection: range)
    }

    func selectedRanges() -> [NSRange]? {
        guard let ranges = Self.attribute(element, kAXSelectedTextRangesAttribute) as? [AnyObject],
              ranges.count == 1, let range = Self.decodeRange(ranges[0]),
              let focused = Self.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
              CFEqual(focused, element) else { return nil }
        return [range]
    }

    func select(_ range: NSRange) -> Bool {
        var selection = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &selection), settable(kAXSelectedTextRangeAttribute),
              ownsFocus else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func replaceSelection(_ text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
