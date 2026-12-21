import SwiftUI

extension FloweyDesign {
    struct Wave: Shape {
        var level: Double

        var animatableData: Double {
            get { level }
            set { level = newValue }
        }

        func path(in rect: CGRect) -> Path {
            let width = max(0, rect.width - 2)
            let center = rect.midY
            let rise = max(0, rect.height / 2 - 1) * (level.isFinite ? min(1, max(0, level)) : 0)
            let start = rect.minX + 1
            return Path { path in
                path.move(to: CGPoint(x: start, y: center))
                let envelope: [CGFloat] = [0, -0.18, 0.26, -0.62, 0.91, -1, 0.6, -0.28, 0.14, 0]
                let span = width / CGFloat(envelope.count - 1)
                for index in 1..<envelope.count {
                    let x = start + CGFloat(index) * span
                    let y = center + envelope[index] * rise
                    path.addCurve(to: CGPoint(x: x, y: y),
                                  control1: CGPoint(x: x - span * 0.5, y: center + envelope[index - 1] * rise),
                                  control2: CGPoint(x: x - span * 0.5, y: y))
                }
            }
        }
    }
}
