import AppKit
import SwiftUI
import XCTest
@testable import Flowy

final class FloweyFileTranscriptionNativeFixtureTests: XCTestCase {
    @MainActor private var windows: [NSWindow] = []

    @MainActor
    func testNativeFileWorkspaceFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["FLOWEY_ROW8_FIXTURE_DIR"] else {
            throw XCTSkip("Opt-in native fixture; requires an owned fixture directory")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let wav = folder.appendingPathComponent("example.wav")
        let malformed = folder.appendingPathComponent("malformed.wav")
        let frames = folder.appendingPathComponent("frames", isDirectory: true)
        let original = try Data(contentsOf: wav)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        defer { windows.removeAll() }

        let picker = FloweyFileTranscriptOutput.openPanel()
        picker.directoryURL = folder
        XCTAssertEqual(picker.allowedContentTypes, [.wav])
        XCTAssertTrue(picker.canChooseFiles)
        XCTAssertFalse(picker.canChooseDirectories)
        XCTAssertFalse(picker.allowsMultipleSelection)
        XCTAssertFalse(picker.canDownloadUbiquitousContents)
        XCTAssertEqual(picker.directoryURL?.standardizedFileURL, folder.standardizedFileURL)
        let save = FloweyFileTranscriptOutput.savePanel(for: wav.lastPathComponent)
        XCTAssertEqual(save.allowedContentTypes, [.utf8PlainText])
        XCTAssertEqual(save.nameFieldStringValue, "example-transcript.txt")
        print("native_panels=constructed_not_presented owned_picker_directory=\(folder.path)")

        let unavailable = FloweyFileTranscription(preparedWhisper: { nil })
        try render(unavailable, label: "idle", in: frames)
        let first = try XCTUnwrap(unavailable.start(wav))
        try render(unavailable, label: "reading", in: frames)
        await first.value
        XCTAssertEqual(unavailable.state, .failed(name: "example.wav", error: .modelNotReady))
        try render(unavailable, label: "missing-model", in: frames)
        await unavailable.start(malformed)?.value
        XCTAssertEqual(unavailable.state, .failed(name: "malformed.wav", error: .unsupported))
        try render(unavailable, label: "malformed", in: frames)

        let entered = expectation(description: "Real audio reaches the stub recognition boundary")
        let stub = "Fixture stub only. This sentence was not recognized by Whisper."
        var resume: CheckedContinuation<String, Never>?
        var sampleCounts: [Int] = []
        let job = FloweyFileTranscription { audio in
            sampleCounts.append(audio.count)
            XCTAssertTrue(audio.contains { abs($0) > 0.01 })
            if sampleCounts.count == 1 {
                return await withCheckedContinuation { continuation in
                    resume = continuation
                    entered.fulfill()
                }
            }
            return stub
        }
        let held = try XCTUnwrap(job.start(wav))
        await fulfillment(of: [entered], timeout: 5)
        let release = try XCTUnwrap(resume)
        do {
            defer { release.resume(returning: "LATE STUB") }
            XCTAssertEqual(job.state, .transcribing(name: "example.wav"))
            try render(job, label: "transcribing", in: frames)
            job.cancel()
            try render(job, label: "cancelling", in: frames)
        }
        await held.value
        XCTAssertEqual(job.state, .cancelled(name: "example.wav"))
        try render(job, label: "cancelled", in: frames)

        await job.start(wav)?.value
        XCTAssertEqual(job.state, .result(name: "example.wav", text: stub))
        XCTAssertEqual(sampleCounts.count, 2)
        XCTAssertEqual(sampleCounts.first, sampleCounts.last)
        print("real_decode_samples_at_16k=\(sampleCounts) result_source=stub")
        try render(job, label: "stub-result", in: frames)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let export = folder.appendingPathComponent("stub-export.txt")
        XCTAssertTrue(FloweyFileTranscriptOutput.copy(stub, to: board))
        let copied = try XCTUnwrap(board.string(forType: .string))
        XCTAssertEqual(copied, stub)
        try FloweyFileTranscriptOutput.export(copied, to: export)
        XCTAssertEqual(try String(contentsOf: export, encoding: .utf8), stub)
        XCTAssertEqual(try Data(contentsOf: wav), original)
    }

    @MainActor
    private func render(_ job: FloweyFileTranscription, label: String, in folder: URL) throws {
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for width in [320, 560] {
                let bounds = NSRect(x: 0, y: 0, width: width, height: 316)
                let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: FloweyFileTranscriptionView(job: job)
                    .frame(width: bounds.width, height: bounds.height)
                    .environment(\.controlActiveState, .key))
                host.sizingOptions = []
                window.contentView = host
                windows.append(window)
                window.setContentSize(bounds.size)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.size, bounds.size)
                XCTAssertFalse(window.isVisible)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: Int(bounds.height) * 2,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                bitmap.size = bounds.size
                host.cacheDisplay(in: bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let name = "\(theme)-\(width)-\(label).png"
                try png.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
                print("frame=\(name) appearance=\(host.effectiveAppearance.name) visible=\(window.isVisible)")
            }
        }
    }
}
