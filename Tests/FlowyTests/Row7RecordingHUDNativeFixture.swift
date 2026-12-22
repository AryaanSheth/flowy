#if FLOWEY_ROW7_RENDER
import AppKit
import XCTest
@testable import Flowy

@MainActor
final class Row7RecordingHUDNativeFixture: XCTestCase {
    func testOffscreenPanels() async throws {
        try render()
    }

    private func render() throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try XCTUnwrap(env["RUN_TMP"])).appendingPathComponent("hud")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited {
            XCTAssertTrue(app.setActivationPolicy(.prohibited))
        }
        XCTAssertEqual(app.activationPolicy(), .prohibited)
        let states: [RecordingHUD] = [
            .starting, .listening, .processing, .delivery(.inserted), .delivery(.insertedWithoutCopy),
            .delivery(.requested(copied: true)), .delivery(.requested(copied: false)), .delivery(.copied),
            .delivery(.failed), .cancelled(checkField: true), .cancelled(checkField: false),
            .blocked("Microphone access is not authorized."), .recognitionFailed, .preview
        ]
        let controller = OverlayWindowController()
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            controller.prepare(.starting, availableWidth: 280).appearance = NSAppearance(named: appearance)
            for width in [280, 168] {
                for (index, state) in states.enumerated() {
                    let panel = controller.prepare(state, availableWidth: CGFloat(width))
                    let host = try XCTUnwrap(panel.contentView)
                    controller.update(level: 0.8)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(host.effectiveAppearance.name, appearance)
                    XCTAssertFalse(panel.isVisible || panel.canBecomeKey || panel.canBecomeMain || panel.isKeyWindow)
                    XCTAssertTrue(panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel))
                    XCTAssertNil(app.keyWindow)
                    let bounds = host.bounds
                    print("HUD \(theme) \(width) \(state) \(bounds.size) visible=\(panel.isVisible) key=\(panel.isKeyWindow)")
                    XCTAssertGreaterThan(bounds.width, 50)
                    XCTAssertLessThanOrEqual(bounds.width, CGFloat(width))
                    XCTAssertGreaterThanOrEqual(bounds.height, 28)
                    switch state {
                    case .starting, .listening, .processing, .delivery(.inserted), .cancelled(false), .preview:
                        XCTAssertLessThanOrEqual(bounds.width, 100)
                        XCTAssertLessThanOrEqual(bounds.height, 32)
                    default:
                        XCTAssertGreaterThan(bounds.height, 32)
                    }
                    if width == 168, state == .delivery(.requested(copied: false)) {
                        XCTAssertGreaterThanOrEqual(bounds.height, 76)
                    }
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                        pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                    bitmap.size = bounds.size
                    host.cacheDisplay(in: bounds, to: bitmap)
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: directory.appendingPathComponent("\(theme)-\(width)-\(index).png"), options: .withoutOverwriting)
                    if state.terminal {
                        controller.show(state)
                        XCTAssertFalse(panel.isVisible, "Unexpected post-recording popup for \(state)")
                    }
                }
            }
        }
    }
}
#endif
