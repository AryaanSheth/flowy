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
        switch self {
        case .blocked(let reason): return reason
        case .recognitionFailed: return "Check the microphone and the Flowy menu for details."
        case .preview: return "Private preview only."
        case .cancelled(true): return "Check the original field for partial text."
        case .delivery(.insertedWithoutCopy): return "Clipboard copy unconfirmed."
        case .delivery(.requested(let copied)):
            return "Check the field before pasting. " + (copied ? "Final text copied." : "Final text in History.")
        case .delivery(.copied): return "Check the original field before pasting."
        case .delivery(.failed): return "Check the field. Recover the final text from History."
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
    private var hideWorkItem: DispatchWorkItem?

    init() {
        panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: true)
        panel.level = .floating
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
        model.level = 0
        let host = NSHostingView(rootView: OverlayPill(state: state, model: model)
            .frame(width: state.detail == nil ? nil : min(280, availableWidth))
            .fixedSize(horizontal: false, vertical: true))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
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
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let detail = state.detail {
            VStack(spacing: FloweyDesign.Space.tight) {
                FloweyDesign.StatusLabel(title: state.title, symbol: state.status.symbol, tone: state.status.tone)
                Text(detail)
                    .font(FloweyDesign.TypeStyle.detail)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(FloweyDesign.Space.related)
            .background(FloweyDesign.canvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(contrast == .increased ? Color.primary : Color(nsColor: .separatorColor))
            }
            .accessibilityElement(children: .combine)
        } else {
            FloweyDesign.SessionPill(status: state.status, level: model.level)
        }
    }
}
