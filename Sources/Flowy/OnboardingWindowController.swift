import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    let setup: SetupSession
    private let onClose: () -> Void
    var isKey: Bool { NSApp.isActive && window.isVisible && window.isKeyWindow }

    init(model: AppModel, phase: SetupSession.Phase, shortcut: RegisteredShortcutState,
         onClose: @escaping () -> Void, onComplete: @escaping () -> Void) {
        setup = SetupSession(model: model, phase: phase)
        self.onClose = onClose
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 548),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Flowy Setup"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(FloweyDesign.Instrument(scheme: .dark, contrast: .standard).paper)
        window.contentMinSize = NSSize(width: 480, height: 460)
        window.center()
        window.isReleasedWhenClosed = false

        super.init()

        let content = OnboardingView(
            model: model,
            setup: setup,
            shortcut: shortcut,
            close: { [weak self] in self?.close() },
            complete: onComplete
        )
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        window.delegate = self
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        setup.discard()
        onClose()
    }
}
