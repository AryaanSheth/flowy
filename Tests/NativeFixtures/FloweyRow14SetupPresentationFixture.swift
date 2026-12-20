import AppKit
import SwiftUI

@main
@MainActor
private enum FloweyRow14SetupPresentationFixture {
    private typealias Setup = SetupPresentation

    private enum Scenario: String {
        case welcome, denied, clipboard, restricted, ready, starting, listening, transcribing, waiting, result, failed, finish

        var step: Setup.Step {
            let shortcut = Setup.Shortcut.available(instructions: "Hold Option + Space while speaking, then release to stop.")
            switch self {
            case .welcome: return .welcome
            case .denied:
                return .access(backend: "Apple Speech Recognition", permissions: [
                    .init(id: .microphone, status: .denied, explanation: "Lets Flowy hear you while recording.",
                          recovery: "Turn on Flowy in System Settings → Privacy & Security → Microphone.",
                          action: .openSettings),
                    .init(id: .speechRecognition, status: .pending,
                          explanation: "Lets Apple recognize speech on this Mac.", action: .request),
                    .init(id: .accessibility, status: .off,
                          explanation: "Optional for insertion. Without it, copy and paste manually.")
                ], canContinue: false, clipboardOnly: true)
            case .clipboard:
                return .access(backend: "Whisper", permissions: [
                    .init(id: .microphone, status: .allowed, explanation: "Lets Flowy hear you while recording."),
                    .init(id: .accessibility, status: .off,
                          explanation: "Optional for insertion. Without it, copy and paste manually.",
                          action: .openSettings)
                ], canContinue: true, clipboardOnly: true)
            case .restricted:
                return .access(backend: "Apple Speech Recognition", permissions: [
                    .init(id: .microphone, status: .waiting, explanation: "Lets Flowy hear you while recording."),
                    .init(id: .speechRecognition, status: .restricted,
                          explanation: "Lets Apple recognize speech on this Mac.",
                          recovery: "Check Screen Time restrictions or contact your administrator."),
                    .init(id: .accessibility, status: .off, explanation: "Optional for insertion.",
                          action: .openSettings, actionEnabled: false)
                ], canContinue: false, clipboardOnly: false)
            case .ready: return .practice(shortcut: shortcut, preview: .ready)
            case .starting: return .practice(shortcut: shortcut, preview: .starting)
            case .listening: return .practice(shortcut: shortcut, preview: .listening)
            case .transcribing: return .practice(shortcut: shortcut, preview: .transcribing)
            case .waiting: return .practice(shortcut: shortcut, preview: .waiting)
            case .result: return .practice(shortcut: shortcut, preview: .result("The red notebook is on the table."))
            case .failed: return .practice(shortcut: .unavailable, preview: .failed("No speech was recognized."))
            case .finish:
                return .finish(shortcut: shortcut,
                               delivery: "Clipboard only. After transcription, press Command + V to paste.")
            }
        }

        var stageActions: [Setup.Action] {
            switch self {
            case .welcome, .waiting: return [.advance]
            case .denied: return [.permission(.microphone, .openSettings), .permission(.speechRecognition, .request)]
            case .clipboard: return [.permission(.accessibility, .openSettings), .advance]
            case .restricted: return []
            case .ready: return [.startPractice, .advance]
            case .starting, .transcribing: return [.discardPractice]
            case .listening: return [.stopPractice, .discardPractice]
            case .result, .failed: return [.startPractice, .discardPractice, .advance]
            case .finish: return [.finish]
            }
        }

        var disabledActions: [Setup.Action] {
            switch self {
            case .denied, .starting, .listening, .transcribing: return [.advance]
            case .restricted: return [.permission(.accessibility, .openSettings), .advance]
            case .waiting: return [.startPractice]
            default: return []
            }
        }
    }

    private enum Failure: Error {
        case usage, geometry, bitmap
        case callbacks(expected: [Setup.Action], observed: [Setup.Action])
    }

    static func main() {
        do {
            try run()
        } catch {
            let message = """
                Row 14 fixture: \(error)
                Usage: row14-fixture light|dark 360...640 400...620 <scenario> <output.png>

                """
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        guard args.count == 6, ["light", "dark"].contains(args[1]),
              let width = Int(args[2]), (360...640).contains(width),
              let height = Int(args[3]), (400...620).contains(height),
              let scenario = Scenario(rawValue: args[4]) else { throw Failure.usage }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard app.activationPolicy() == .prohibited else { throw Failure.geometry }
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: args[1] == "dark" ? .darkAqua : .aqua)
        var observed: [Setup.Action] = []
        let presentation = Setup(step: scenario.step) { observed.append($0) }
        let host = NSHostingView(rootView: presentation
            .frame(width: bounds.width, height: bounds.height)
            .environment(\.controlActiveState, .key))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(bounds.size)
        host.layoutSubtreeIfNeeded()
        guard host.bounds.size == bounds.size, !window.isVisible,
              let png = capture(host, bounds: bounds) else { throw Failure.bitmap }
        guard observed.isEmpty else { throw Failure.callbacks(expected: [], observed: observed) }

        // Invoke the exact control descriptors wired into the native buttons, not pointer or keyboard events.
        let stageControls: [Setup.Control]
        switch presentation.step {
        case let .access(_, permissions, _, _): stageControls = permissions.compactMap(\.control)
        case let .practice(_, preview): stageControls = presentation.controls(for: preview)
        default: stageControls = []
        }
        let controls = stageControls + [presentation.laterControl]
            + [presentation.backControl, presentation.primaryControl].compactMap { $0 }
        let nav: [Setup.Action] = scenario == .welcome ? [.setUpLater] : [.setUpLater, .back]
        let expected = scenario.stageActions + nav
        for control in controls {
            control.activate(presentation.onAction)
        }
        let callbacksMatch = observed.count == expected.count
            && expected.allSatisfy { action in observed.filter { $0 == action }.count == 1 }
        guard callbacksMatch else { throw Failure.callbacks(expected: expected, observed: observed) }
        let disabled = controls.filter { !$0.enabled }.map(\.action)
        guard disabled == scenario.disabledActions else {
            throw Failure.callbacks(expected: scenario.disabledActions, observed: disabled)
        }
        print("callbacks \(scenario.rawValue): \(observed.map { "\($0)" }.joined(separator: ", "))")
        print("disabled, no callback: \(disabled.map { "\($0)" }.joined(separator: ", "))")
        guard !window.isVisible else { throw Failure.geometry }
        try png.write(to: URL(fileURLWithPath: args[5]), options: .atomic)
        print("render \(scenario.rawValue) \(width)×\(height) \(host.effectiveAppearance.name.rawValue) visible=\(window.isVisible)")
    }

    private static func capture(_ host: NSView, bounds: NSRect) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width) * 2, pixelsHigh: Int(bounds.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = bounds.size
        host.cacheDisplay(in: bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
