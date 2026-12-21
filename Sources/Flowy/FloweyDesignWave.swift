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
            let rise = rect.height * 0.84 * level
            let start = rect.minX + 1
            return Path { path in
                path.move(to: CGPoint(x: start, y: center))
                for index in 0..<2 {
                    let x = start + Double(index) * width / 2
                    path.addCurve(to: CGPoint(x: x + width * 0.5, y: center),
                                  control1: CGPoint(x: x + width * 0.15, y: center - rise),
                                  control2: CGPoint(x: x + width * 0.35, y: center + rise))
                }
            }
        }
    }
}
