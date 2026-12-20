import AppKit
import SwiftUI

struct FloweyRow6Preview: View {
    @State private var showMeter: Bool
    @State private var level = 0.68
    @State private var practiceText: String
    @State private var practiceStarted: Bool
    @FocusState private var practiceFocused: Bool
    let requestPracticeFocus: Bool
#if FLOWEY_ROW6_RENDER
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
#endif

    init(requestPracticeFocus: Bool = false, edited: Bool = false) {
        self.requestPracticeFocus = requestPracticeFocus
        _showMeter = State(initialValue: !edited)
        _practiceText = State(initialValue: edited ? "The red notebook" : "")
        _practiceStarted = State(initialValue: edited)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
            VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                Text("Dictation preview")
                    .font(FloweyDesign.TypeStyle.title)
                    .accessibilityAddTraits(.isHeader)
                Text("Preview the recording indicator and try the controls without recording.")
                    .font(FloweyDesign.TypeStyle.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                FloweyDesign.SectionHeading(title: "Recording indicator")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)],
                          alignment: .leading, spacing: FloweyDesign.Space.related) {
                    ForEach(FloweyDesign.SessionStatus.allCases, id: \.self) { status in
                        FloweyDesign.SessionPill(status: status, level: showMeter ? level : nil)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
                FloweyDesign.SectionHeading(title: "Private practice", detail: "Nothing leaves this preview.")
                FloweyDesign.Switch(title: "Show input activity", isOn: $showMeter)
                FloweyDesign.LevelSlider(title: "Sample input level", value: $level)
                    .disabled(!showMeter)
                VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                    Text("Sample phrase").accessibilityHidden(true)
                    TextField("Sample phrase", text: $practiceText, prompt: Text("The red notebook"))
                        .textFieldStyle(.roundedBorder)
                        .focused($practiceFocused)
                        .overlay {
                            if practiceFocused {
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                HStack(spacing: FloweyDesign.Space.related) {
                    FloweyDesign.Action(title: practiceStarted ? "Stop Practice" : "Start Practice", prominent: true) {
                        practiceStarted.toggle()
                    }
                    FloweyDesign.Action(title: "Clear") { practiceText = "" }
                        .disabled(practiceText.isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(FloweyDesign.Space.section)
        .background(FloweyDesign.canvas)
        .onAppear {
            if requestPracticeFocus { practiceFocused = true }
#if FLOWEY_ROW6_RENDER
            print("contrast=\(contrast) reduceMotion=\(reduceMotion)")
#endif
        }
#if FLOWEY_ROW6_RENDER
        .onChange(of: practiceFocused) { print("practiceFocused=\($0)") }
#endif
    }
}

#if FLOWEY_ROW6_RENDER
@main
@MainActor
private enum FloweyRow6Render {
    private enum RenderError: Error {
        case usage, geometry, bitmap
    }

    static func main() {
        do {
            try render()
        } catch {
            FileHandle.standardError.write(Data("""
                row6-preview: \(error)
                Usage: row6-preview light|dark|contrast-light|contrast-dark 312…720 rest|focus|edited|reduced output.png

                """.utf8))
            exit(1)
        }
    }

    private static func render() throws {
        let args = CommandLine.arguments
        guard args.count == 5,
              let width = Int(args[2]), (312...720).contains(width),
              ["rest", "focus", "edited", "reduced"].contains(args[3]) else { throw RenderError.usage }
        let appearance: NSAppearance.Name
        switch args[1] {
        case "light": appearance = .aqua
        case "dark": appearance = .darkAqua
        case "contrast-light": appearance = .accessibilityHighContrastAqua
        case "contrast-dark": appearance = .accessibilityHighContrastDarkAqua
        default: throw RenderError.usage
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let bounds = NSRect(x: 0, y: 0, width: width, height: 624)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView:
            FloweyRow6Preview(requestPracticeFocus: args[3] == "focus", edited: args[3] == "edited")
                .frame(width: bounds.width, height: bounds.height)
                .environment(\.controlActiveState, .key)
                .environment(\._colorSchemeContrast, args[1].hasPrefix("contrast-") ? .increased : .standard)
                .environment(\._accessibilityReduceMotion, args[3] == "reduced")
        )
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(bounds.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.20))
        host.layoutSubtreeIfNeeded()
        guard host.bounds.size == bounds.size, !window.isVisible else { throw RenderError.geometry }

        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: width * 2, pixelsHigh: Int(bounds.height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw RenderError.bitmap }
        bitmap.size = bounds.size
        host.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw RenderError.bitmap }
        try png.write(to: URL(fileURLWithPath: args[4]), options: .atomic)
        print("appearance=\(host.effectiveAppearance.name.rawValue) width=\(host.bounds.width) height=\(host.bounds.height) visible=\(window.isVisible) firstResponder=\(String(describing: window.firstResponder.map { type(of: $0) }))")
    }
}
#else
struct FloweyRow6PreviewProvider: PreviewProvider {
    static var previews: some View {
        FloweyRow6Preview().frame(width: 520, height: 624)
    }
}
#endif
