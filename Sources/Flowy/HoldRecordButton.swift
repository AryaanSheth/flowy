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

    // Brand teal
    private static let teal    = NSColor(red: 0.102, green: 0.686, blue: 0.678, alpha: 1.0)
    private static let tealDim = NSColor(red: 0.086, green: 0.580, blue: 0.573, alpha: 1.0)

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
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)

        let fill: NSColor
        if isRecording {
            fill = NSColor.systemRed.withAlphaComponent(mouseIsDown ? 0.75 : 1.0)
        } else if canStart {
            fill = mouseIsDown ? Self.tealDim : Self.teal
        } else {
            fill = .disabledControlTextColor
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
            .foregroundColor: NSColor.white,
            .paragraphStyle: para,
        ]
        text.draw(in: rect.insetBy(dx: 12, dy: 14), withAttributes: attrs)
    }

}
