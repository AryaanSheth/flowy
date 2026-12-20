import AppKit
import SwiftUI
import XCTest
@testable import Flowy

final class Row9OffscreenNativeFixtureTests: XCTestCase {
    @MainActor
    func testRenderSetupAndSettingsWithoutOrderingAWindow() async throws {
        guard let directory = ProcessInfo.processInfo.environment["FLOWEY_ROW9_RENDER_DIR"] else {
            throw XCTSkip("Set FLOWEY_ROW9_RENDER_DIR to request native renders.")
        }
        let output = URL(fileURLWithPath: directory)
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited {
            _ = app.setActivationPolicy(.prohibited)
        }
        guard app.activationPolicy() == .prohibited && !app.isActive else {
            return XCTFail("Native fixture requires a non-activating XCTest host.")
        }

        for theme in [NSAppearance.Name.aqua, .darkAqua] {
            for width in [480, 560] {
                let height = width == 480 ? 460 : 548
                for scenario in ["welcome", "denied", "recovered", "deferred-resumed", "listening",
                                 "signal-detected", "result", "failed", "finish"] {
                    let rig = makeScenario(scenario)
                    defer { rig.tearDown() }
                    try capture(rig.surface, scenario, theme, width, height, in: output)
                }
                try capture(Row9SettingsCapture(page: .record), "settings-daily", theme, width, height, in: output)
                try capture(Row9SettingsCapture(page: .capture), "settings-advanced",
                            theme, width, height, in: output)
            }
            let rig = makeScenario("denied")
            defer { rig.tearDown() }
            try capture(rig.surface, "denied", theme, 360, 520, in: output)
            try capture(Row9SettingsCapture(page: .capture), "settings-advanced", theme, 440, 400, in: output)
            try capture(Row9SettingsCapture(page: .record), "settings-daily", theme, 440, 400, in: output)
        }
        XCTAssertFalse(app.isActive)
    }

    @MainActor
    private func makeScenario(_ scenario: String) -> Row9SetupRig {
        let rig = Row9SetupRig()
        switch scenario {
        case "welcome":
            rig.reopen(at: .welcome)
        case "denied":
            rig.access.microphone = .denied
            rig.access.speech = .pending
            rig.setup.refreshAccess()
        case "recovered":
            rig.access.microphone = .denied
            rig.setup.refreshAccess()
            rig.send(.permission(.microphone, .openSettings))
            XCTAssertEqual(rig.opened, [.microphone])
            rig.access.microphone = .allowed
            rig.setup.refreshAccess()
            XCTAssertTrue(rig.surface.presentation.primaryControl.enabled)
        case "deferred-resumed":
            let presentation = rig.surface.presentation
            presentation.laterControl.activate(presentation.onAction)
            XCTAssertEqual(rig.closed, 1)
            XCTAssertEqual(rig.starts, 0)
            rig.reopen()
        case "listening", "signal-detected", "result", "failed", "finish":
            rig.send(.advance)
            if scenario == "failed" { rig.startFailure = "The selected microphone is unavailable." }
            rig.send(.startPractice)
            if scenario == "signal-detected" || scenario == "result" {
                rig.emitLevel(0.4) // Synthetic callback evidence, not hardware audio.
            }
            if scenario == "result" || scenario == "finish" {
                rig.send(.stopPractice)
                rig.finish(transcript: "The red notebook is on the table.")
                if scenario == "finish" { rig.send(.advance) }
            }
        default:
            XCTFail("Unexpected scenario \(scenario)")
        }
        return rig
    }

    @MainActor
    private func capture<V: View>(_ root: V, _ scenario: String, _ theme: NSAppearance.Name,
                                  _ width: Int, _ height: Int, in output: URL) throws {
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: theme)
        let host = NSHostingView(rootView: root
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            .background(FloweyDesign.canvas)
            .environment(\.controlActiveState, .key))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(bounds.size)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.size, bounds.size)
        XCTAssertEqual(host.effectiveAppearance.name, theme)
        XCTAssertFalse(window.isVisible)

        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = bounds.size
        host.cacheDisplay(in: bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertFalse(window.isVisible)
        let appearance = theme == .darkAqua ? "dark" : "light"
        let name = "\(appearance)-\(width)-\(scenario).png"
        try png.write(to: output.appendingPathComponent(name), options: .atomic)
        print("Row9 render \(name) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) visible=\(window.isVisible)")
    }
}

private struct Row9SettingsCapture: View {
    @State var page: SettingsPage
    @State private var draft = AppConfig()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsNavigation(selection: $page)
            Divider()
            if page.group == .advanced {
                SettingsCaptureOptions(draft: $draft)
            } else {
                SettingsShortcutEditor(keys: $draft.hotkey, mode: $draft.hotkeyMode,
                                       effective: .init(keys: "Ctrl+F8", mode: .toggle))
            }
        }
    }
}
