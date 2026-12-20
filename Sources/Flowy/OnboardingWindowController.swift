import AppKit
import SwiftUI

@MainActor
final class SetupSession: ObservableObject {
    enum Phase: Int {
        case welcome, access, practice, finish

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .access: return "Access"
            case .practice: return "Practice"
            case .finish: return "Finish"
            }
        }
    }

    @Published var phase: Phase
    @Published var shortcutAvailable: Bool
    @Published private(set) var attempted = false
    @Published private(set) var capturing = false
    private let model: AppModel

    init(model: AppModel, phase: Phase, shortcutAvailable: Bool) {
        self.model = model
        self.phase = phase
        self.shortcutAvailable = shortcutAvailable
    }

    func start() {
        guard phase == .practice, model.status == .idle else { return }
        attempted = true
        capturing = true
        model.startPracticeRecording()
        if model.status == .idle { capturing = false }
    }

    func statusChanged(_ status: AppStatus) {
        if status == .idle { capturing = false }
        if status == .recording && !capturing { attempted = false }
    }

    func discard() {
        model.discardPracticeRecording()
        attempted = false
        capturing = false
    }

    func back() {
        switch phase {
        case .welcome: break
        case .access: phase = .welcome
        case .practice:
            discard()
            phase = .access
        case .finish: phase = .practice
        }
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    let setup: SetupSession
    private let onClose: () -> Void
    var isKey: Bool { NSApp.isActive && window.isVisible && window.isKeyWindow }

    init(model: AppModel, phase: SetupSession.Phase, shortcutAvailable: Bool,
         onClose: @escaping () -> Void, onComplete: @escaping () -> Void) {
        setup = SetupSession(model: model, phase: phase, shortcutAvailable: shortcutAvailable)
        self.onClose = onClose
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 548),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Flowy Setup"
        window.contentMinSize = NSSize(width: 480, height: 400)
        window.center()
        window.isReleasedWhenClosed = false

        super.init()

        let content = OnboardingView(
            model: model,
            setup: setup,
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
