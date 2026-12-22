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

    var compact: Bool {
        self == .preview || detail == nil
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
            DispatchQueue.main.asyncAfter(deadline: .now() + (state.compact ? 1.5 : 5), execute: item)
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
            if state.compact {
                surface(in: Capsule(style: .circular)) {
                    signal
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: min(availableWidth, state == .listening && !reduceMotion ? 96 : 56),
                               height: 30)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(state.title))
                .accessibilityValue(Text(state.detail ?? ""))
            } else if let detail = state.detail {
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
                .accessibilityElement(children: .combine)
            }
        }
        .frame(width: state.compact ? nil : min(280, availableWidth))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var signal: some View {
        switch state {
        case .listening:
            HStack(spacing: 7) {
                Image(systemName: "mic.fill").foregroundStyle(ink.signal)
                if !reduceMotion { meter }
            }
        case .preview:
            Image(systemName: "lock.fill").foregroundStyle(ink.signal)
        case .delivery(.inserted):
            Image(systemName: "checkmark").foregroundStyle(ink.signal)
        case .cancelled:
            Image(systemName: "xmark").foregroundStyle(ink.caption)
        default:
            Image(systemName: state.status.symbol).foregroundStyle(ink.caption)
        }
    }

    private func surface<S: InsettableShape, Content: View>(in shape: S, content: () -> Content) -> some View {
        content()
            .background(ink.paper, in: shape)
            .overlay {
                shape.strokeBorder(ink.rule, lineWidth: contrast == .increased ? 2 : 1)
            }
    }

    private var meter: some View {
        let level = model.level.isFinite ? min(max(model.level, 0), 1) : 0
        let colors = contrast != .increased && scheme == .dark
            ? [Instrument.blue, ink.signal, Color.white, ink.signal] : [ink.signal, ink.signal]
        return FloweyDesign.Wave(level: level)
            .stroke(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.5, lineCap: .round))
            .frame(width: 52, height: 16)
            .animation(.easeOut(duration: 0.09), value: level)
    }
}
