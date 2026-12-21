import SwiftUI

extension FloweyDesign {
    struct TidalWave: View {
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.colorScheme) private var scheme

        private static let grain: CGImage? = {
            let side = 256
            var seed: UInt64 = 0x544944414C
            func uniform() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double((seed >> 32) + 1) / 4294967297
            }
            let pixels = (0..<(side * side)).map { _ -> UInt8 in
                let sample = sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform())
                return UInt8(clamping: Int(128 + 50 * sample))
            }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
            return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: [], provider: provider, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)
        }()

        var body: some View {
            let simple = reduceTransparency || contrast == .increased
            let light = scheme == .light
            let crest = light ? Instrument.action : Instrument.turquoise
            let colors = [Instrument.blue, crest, light ? crest : .white, crest, Instrument.blue]
            let spectrum = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            ZStack {
                if !simple {
                    ForEach(1...12, id: \.self) { width in
                        Ribbon(depth: 0)
                            .stroke(spectrum, lineWidth: CGFloat(width * width) * 0.7)
                            .opacity(0.09 / Double(width).squareRoot())
                    }
                    Ribbon(depth: 0, filled: true)
                        .fill(LinearGradient(colors: [crest.opacity(0.8), Instrument.blue.opacity(0.28), .clear],
                                             startPoint: .top, endPoint: .bottom))
                    ForEach(1...24, id: \.self) { index in
                        Ribbon(depth: CGFloat(index) / 24)
                            .stroke(spectrum, lineWidth: 0.65)
                            .opacity(0.44 - Double(index) / 80)
                    }
                }
                Ribbon(depth: 0).stroke(spectrum, lineWidth: simple ? 3 : 1.6)
                Ribbon(depth: 1).stroke(spectrum, lineWidth: 1)
                if !simple, let grain = Self.grain {
                    Image(decorative: grain, scale: 2)
                        .resizable(resizingMode: .tile)
                        .interpolation(.none)
                        .opacity(0.13)
                }
            }
            .compositingGroup()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .white, location: 0.19),
                                         .init(color: .white, location: 0.76),
                                         .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }

        private struct Ribbon: Shape {
            let depth: CGFloat
            var filled = false

            func path(in rect: CGRect) -> Path {
                func point(_ x: CGFloat, _ y: CGFloat, _ end: CGFloat) -> CGPoint {
                    CGPoint(x: rect.minX + x * rect.width, y: rect.minY + (y + (end - y) * depth) * rect.height)
                }
                var line = Path()
                line.move(to: point(-0.04, 0.55, 0.57))
                line.addCurve(to: point(0.34, 0.52, 0.4), control1: point(0.09, 0.25, 1.12),
                              control2: point(0.2, 1.11, 0.13))
                line.addCurve(to: point(0.66, 0.62, 0.72), control1: point(0.5, -0.04, 0.5),
                              control2: point(0.56, 0.16, 1.18))
                line.addCurve(to: point(1.04, 0.29, 0.66), control1: point(0.77, 1.19, 0.32),
                              control2: point(0.91, 0.61, -0.18))
                if filled {
                    line.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    line.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    line.closeSubpath()
                }
                return line
            }
        }
    }
}
