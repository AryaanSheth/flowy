import AppKit
import SwiftUI

enum RecordingHUD: Equatable {
    case starting, listening, processing, preview
    case blocked(String)
    case recognitionFailed
    case cancelled(checkField: Bool)
    case delivery(TextOutput.Outcome)

    var status: FloweyDesign.SessionStatus {
        switch self {
        case .starting: return .starting
        case .listening: return .listening
        case .processing: return .processing
        case .preview: return .ready
        case .cancelled: return .cancelled
        case .delivery(.inserted), .delivery(.insertedWithoutCopy): return .inserted
        case .delivery(.requested): return .insertionRequested
        case .delivery(.copied): return .copied
        case .blocked, .recognitionFailed, .delivery(.failed): return .failed
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .preview: return "Practice complete"
        case .blocked: return "Recording didn’t start"
        case .recognitionFailed: return "No transcript"
        default: return status.label
        }
    }

    var detail: String? {
        let recovery = "Open History → Latest recording."
        switch self {
        case .blocked(let reason): return reason
        case .recognitionFailed: return "Check the microphone and the Flowy menu for details."
        case .preview: return "Private preview only."
        case .cancelled(true): return "Check the original field for partial text."
        case .delivery(.insertedWithoutCopy): return "Clipboard copy unconfirmed."
        case .delivery(.requested(let copied)):
            return "Check the field before pasting. " + (copied ? "Final text copied." : recovery)
        case .delivery(.copied): return "Check the original field before pasting."
        case .delivery(.failed): return "Check the field. " + recovery
        case .starting, .listening, .processing, .cancelled(false), .delivery(.inserted): return nil
        }
    }

    var terminal: Bool {
        switch self {
        case .starting, .listening, .processing: return false
        case .blocked, .preview, .recognitionFailed, .delivery, .cancelled: return true
        }
    }
}

@MainActor
final class OverlayWindowController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let panel: NSPanel
    private let model = OverlayModel()
    private var host: NSHostingView<OverlayPill>?
    private var hideWorkItem: DispatchWorkItem?

    init() {
        panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: true)
        panel.level = .floating
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    func prepare(_ state: RecordingHUD, availableWidth: CGFloat) -> NSPanel {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.listening = state == .listening
        if state != .processing { model.level = 0 }
        let pill = OverlayPill(state: state, model: model, availableWidth: availableWidth)
        let host: NSHostingView<OverlayPill>
        if let existing = self.host {
            host = existing
            host.rootView = pill
        } else {
            host = NSHostingView(rootView: pill)
            host.sizingOptions = [.intrinsicContentSize]
            panel.contentView = host
            self.host = host
        }
        host.layoutSubtreeIfNeeded()
        panel.setContentSize(host.intrinsicContentSize)
        host.layoutSubtreeIfNeeded()
        return panel
    }

    func show(_ state: RecordingHUD) {
        guard let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let panel = prepare(state, availableWidth: frame.width - 24)
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 12))
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        if state.terminal {
            let item = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
            hideWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (state.detail == nil ? 1.5 : 5), execute: item)
        }
    }

    func update(level: Double) {
        if model.listening { model.level = level }
    }
}

@MainActor
private final class OverlayModel: ObservableObject {
    var listening = false
    @Published var level: Double = 0
}

private struct OverlayPill: View {
    let state: RecordingHUD
    @ObservedObject var model: OverlayModel
    let availableWidth: CGFloat
    var contrastOverride: ColorSchemeContrast? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private typealias Instrument = FloweyDesign.Instrument
    private var contrast: ColorSchemeContrast { contrastOverride ?? systemContrast }
    private var ink: Instrument { Instrument(scheme: scheme, contrast: contrast) }

    var body: some View {
        Group {
            if let detail = state.detail {
                surface(in: RoundedRectangle(cornerRadius: 12, style: .continuous)) {
                    VStack(alignment: .leading, spacing: FloweyDesign.Space.tight) {
                        Label(state.title, systemImage: state.status.symbol)
                            .font(Instrument.label)
                            .foregroundStyle(state.status == .failed ? ink.warning : Color.primary)
                        Text(detail)
                            .font(FloweyDesign.TypeStyle.body)
                            .foregroundStyle(ink.caption)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(FloweyDesign.Space.inset)
                }
            } else {
                surface(in: Capsule(style: .circular)) {
                    HStack(spacing: FloweyDesign.Space.related) {
                        Image(systemName: state == .listening ? "mic.fill" : state.status.symbol)
                            .foregroundStyle(state == .listening ? ink.signal : ink.caption)
                            .accessibilityHidden(true)
                        Text(state.title)
                        if !state.terminal && !reduceMotion {
                            meter.accessibilityHidden(true)
                        }
                    }
                    .font(Instrument.label)
                    .padding(.horizontal, FloweyDesign.Space.inset)
                    .frame(minHeight: 34)
                    .frame(minWidth: state.terminal ? nil : min(154, availableWidth))
                }
            }
        }
        .frame(width: state.detail == nil ? nil : min(280, availableWidth))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func surface<S: InsettableShape, Content: View>(in shape: S, content: () -> Content) -> some View {
        content()
            .background(ink.paper, in: shape)
            .overlay {
                shape.strokeBorder(ink.rule, lineWidth: contrast == .increased ? 2 : 1)
            }
    }

    private var meter: some View {
        let level = state == .listening && model.level.isFinite ? min(max(model.level, 0), 1) : 0
        let colors = state == .listening && contrast != .increased && scheme == .dark
            ? [Instrument.blue, ink.signal, Color.white, ink.signal] : [ink.caption, ink.caption]
        return FloweyDesign.Wave(level: level)
            .stroke(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.5, lineCap: .round))
            .frame(width: min(64, max(28, availableWidth - 140)), height: 20)
            .animation(.easeOut(duration: state == .processing ? 0.24 : 0.09), value: level)
    }
}
