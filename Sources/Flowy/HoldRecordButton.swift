import SwiftUI

struct HoldRecordButton: NSViewRepresentable {
    var isRecording: Bool
    var canStart: Bool
    var onPress:   () -> Void
    var onRelease: () -> Void

    func makeNSView(context: Context) -> HoldRecordButtonView {
        let v = HoldRecordButtonView()
        v.onPress = onPress; v.onRelease = onRelease
        return v
    }

    func updateNSView(_ v: HoldRecordButtonView, context: Context) {
        v.isRecording = isRecording
        v.canStart = canStart
        v.onPress = onPress; v.onRelease = onRelease
    }
}

final class HoldRecordButtonView: NSView {
    var onPress:    (() -> Void)?
    var onRelease:  (() -> Void)?
    var canStart = false { didSet { needsDisplay = true } }
    var isRecording = false {
        didSet {
            guard oldValue != isRecording else { return }
            needsDisplay = true
        }
    }
    private var mouseIsDown = false

    private static let teal = NSColor(FloweyDesign.Instrument.turquoise)

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 44) }

    // MARK: – Mouse

    override func mouseDown(with event: NSEvent) {
        guard canStart, !mouseIsDown else { return }
        mouseIsDown = true
        needsDisplay = true
        onPress?()
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseIsDown else { return }
        mouseIsDown = false
        needsDisplay = true
        onRelease?()
    }

    override func mouseExited(with event: NSEvent) {
        guard mouseIsDown else { return }
        mouseIsDown = false
        needsDisplay = true
        onRelease?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    // MARK: – Drawing

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)

        let fill: NSColor
        if isRecording {
            fill = NSColor(red: 1, green: 0.48, blue: 0.46, alpha: 1)
        } else if canStart {
            fill = mouseIsDown ? Self.teal.highlight(withLevel: 0.25) ?? Self.teal : Self.teal
        } else {
            fill = .labelColor.withAlphaComponent(0.1)
        }
        fill.setFill()
        path.fill()

        drawLabel(isRecording ? "Recording" : "Hold to Record", in: rect)
    }

    private func drawLabel(_ text: String, in rect: NSRect) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: isRecording || canStart ? NSColor.black : NSColor.secondaryLabelColor,
            .paragraphStyle: para,
        ]
        let height = text.size(withAttributes: attrs).height.rounded(.up)
        text.draw(in: rect.insetBy(dx: 8, dy: (rect.height - height) / 2), withAttributes: attrs)
    }

}
