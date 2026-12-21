import AppKit
import SwiftUI
import XCTest
@testable import Flowy

final class SettingsControlsRenderTests: XCTestCase {
    @MainActor
    func testNativeSettingsSectionsWithoutActivatingOrDiscovering() throws {
        guard let path = ProcessInfo.processInfo.environment["FLOWY_SETTINGS_RENDER_DIR"] else {
            throw XCTSkip("Set FLOWY_SETTINGS_RENDER_DIR for offscreen native draws.")
        }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        guard app.activationPolicy() == .prohibited, !app.isActive else { return XCTFail("Host is active") }
        let config = AppConfig(dictionary: ["sea shell": "seashell"])
        var live = config
        live.vocabulary = ["Aster"]
        live.snippets = ["closing": "Thanks,\nAster"]
        live.defaultMode = .mail
        live.appModes = ["com.example.notes": .note]
        live.selectedMode = .custom
        live.customInstruction = "uppercase"
        let store = SettingsWorkspace(current: { live }, persist: { live = $0.sanitized(); return live })
        store.edits.edit(try XCTUnwrap(store.entries.last))
        let binding = Binding(get: { store.draft }, set: { store.draft = $0 })
        let result = TranscriptResult(original: "send the note", text: "SEND THE NOTE", mode: .custom)
        var refreshes = 0
        for theme in [NSAppearance.Name.aqua, .darkAqua] {
            for width in [440, 580] {
                try draw(ModeSettingsControls(draft: binding, bundleID: .constant(""), ruleMode: .constant(.message)),
                         "modes", theme, width, path)
                try draw(SettingsLanguageControls(workspace: store), "language", theme, width, path)
                try draw(LatestTranscriptRecovery(result: result), "recovery", theme, width, path)
                try draw(ProviderStatusControl(status: .checking) { refreshes += 1 }, "provider", theme, width, path)
            }
        }
        XCTAssertEqual(refreshes, 0)
        XCTAssertFalse(app.isActive)
    }

    @MainActor
    private func draw<V: View>(_ root: V, _ name: String, _ theme: NSAppearance.Name,
                               _ width: Int, _ path: String) throws {
        let content = root.padding(24).frame(width: CGFloat(width), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.controlActiveState, .key)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: theme)
        window.contentView = host
        let size = host.fittingSize
        XCTAssertEqual(size.width, CGFloat(width), accuracy: 1)
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(host.effectiveAppearance.name, theme)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let filename = "\(name)-\(theme == .darkAqua ? "dark" : "light")-\(width).png"
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(filename), options: .atomic)
        print("Unordered Settings section \(filename), \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
    }
}
