import AppKit
import SwiftUI

@MainActor
final class SettingsLocation: ObservableObject {
    @Published var page: SettingsPage = .dictation
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let window: NSWindow
    private let location = SettingsLocation()

    init(model: AppModel, shortcut: RegisteredShortcutState) {
        self.model = model

        let content = SettingsView(model: model, shortcut: shortcut, location: location)
        let hostingView = NSHostingView(rootView: content)
        // Keep the window at its fixed contentRect. Without this, NSHostingView's
        // default sizing options let SwiftUI's content drive the window size, so a
        // tab containing a rigid-width NSView (the hotkey recorder) grows the window
        // each time it's shown.
        hostingView.sizingOptions = []
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Flowy Settings"
        window.contentMinSize = NSSize(width: 440, height: 400)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(FloweyDesign.Instrument(scheme: .dark, contrast: .standard).paper)
        window.isOpaque = true
        window.contentView = hostingView
        window.center()
        window.isReleasedWhenClosed = false

        super.init()
        window.delegate = self
    }

    func show(page: SettingsPage? = nil) {
        if let page { location.page = page }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}
