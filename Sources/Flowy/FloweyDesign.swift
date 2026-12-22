import AppKit
import SwiftUI

enum FloweyDesign {
    enum Space {
        static let tight: CGFloat = 4
        static let related: CGFloat = 8
        static let inset: CGFloat = 12
        static let section: CGFloat = 24
    }

    enum TypeStyle {
        static let title: Font = .largeTitle.weight(.semibold)
        static let heading: Font = .title3.weight(.semibold)
        static let body: Font = .body
        static let detail: Font = .callout
        static let compact: Font = .callout.weight(.semibold)
    }

    static let canvas = Color(nsColor: .windowBackgroundColor)
    private static let surface = Color(nsColor: .controlBackgroundColor)

    // Scoped to Setup and the passive recording display.
    struct Instrument {
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast

        private var dark: Bool { scheme == .dark }
        var paper: Color {
            dark ? Color(red: 0.079, green: 0.086, blue: 0.101)
                 : Color(red: 0.965, green: 0.974, blue: 0.99)
        }
        var caption: Color {
            contrast == .increased ? .primary : dark
                ? Color(red: 0.75, green: 0.81, blue: 0.89)
                : Color(red: 0.24, green: 0.31, blue: 0.4)
        }
        var rule: Color {
            contrast == .increased ? .primary : caption.opacity(0.28)
        }

        @ViewBuilder
        func cell(activeFill: Color?) -> some View {
            if let activeFill {
                Capsule().fill(activeFill)
            } else if contrast == .increased {
                Capsule().strokeBorder(rule, lineWidth: 1)
            } else {
                Capsule().fill(rule)
            }
        }

        static let action = Color(red: 0.01, green: 0.38, blue: 0.41)
        static let turquoise = Color(red: 0.36, green: 0.96, blue: 0.85)
        static let blue = Color(red: 0.32, green: 0.65, blue: 1)
        var signal: Color {
            dark ? Self.turquoise : Self.action
        }
        var warning: Color {
            dark ? Color(red: 1, green: 0.73, blue: 0.45)
                 : Color(red: 0.59, green: 0.25, blue: 0.04)
        }
        static let readout = Font.system(size: 23, weight: .medium)
        static let label = Font.system(size: 13, weight: .semibold)
        static let text = Font.system(size: 14)
    }

    enum Tone {
        case neutral, active, success, warning

        fileprivate var color: Color {
            switch self {
            case .neutral: return .secondary
            case .active: return Color(nsColor: .systemTeal)
            case .success: return Color(nsColor: .systemGreen)
            case .warning: return Color(nsColor: .systemOrange)
            }
        }
    }

    enum SessionStatus: CaseIterable {
        case ready, starting, listening, processing, inserted, insertionRequested, copied, failed, cancelled

        var label: LocalizedStringKey {
            switch self {
            case .ready: return "Ready"
            case .starting: return "Starting…"
            case .listening: return "Listening"
            case .processing: return "Transcribing"
            case .inserted: return "Inserted"
            case .insertionRequested: return "Insertion requested"
            case .copied: return "Copied"
            case .failed: return "Couldn’t deliver"
            case .cancelled: return "Cancelled"
            }
        }

        var symbol: String {
            switch self {
            case .ready: return "mic"
            case .starting: return "mic.badge.plus"
            case .listening: return "waveform"
            case .processing: return "ellipsis"
            case .inserted: return "checkmark.circle"
            case .insertionRequested: return "arrow.up.right"
            case .copied: return "doc.on.clipboard"
            case .failed: return "exclamationmark.triangle"
            case .cancelled: return "xmark.circle"
            }
        }

        var tone: Tone {
            switch self {
            case .listening: return .active
            case .inserted, .copied: return .success
            case .failed: return .warning
            default: return .neutral
            }
        }
    }

    struct StatusLabel: View {
        let title: LocalizedStringKey
        let symbol: String
        var tone: Tone = .neutral

        var body: some View {
            HStack(spacing: Space.tight) {
                Image(systemName: symbol)
                    .frame(minWidth: 16)
                    .foregroundStyle(tone.color)
                    .accessibilityHidden(true)
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(TypeStyle.compact)
            .accessibilityElement(children: .combine)
        }
    }

    struct SessionPill: View {
        let status: SessionStatus
        var level: Double?
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: Space.related) {
                StatusLabel(title: status.label, symbol: status.symbol, tone: status.tone)
                if status == .listening, let level {
                    meter(level)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Space.related)
            .padding(.vertical, Space.tight)
            .frame(minHeight: 28)
            .background(surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        contrast == .increased ? Color.primary : Color(nsColor: .separatorColor),
                        lineWidth: contrast == .increased ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }
        }

        private func meter(_ level: Double) -> some View {
            let amplitude = level.isFinite ? min(max(level, 0), 1) : 0
            return HStack(spacing: 1) {
                ForEach(0..<5) { bar in
                    let weight = Double(3 - abs(2 - bar)) / 3
                    let height = reduceMotion ? 4 + weight * 7 : 2 + amplitude * weight * 12
                    Capsule()
                        .fill(contrast == .increased ? Color.primary : Tone.active.color)
                        .frame(width: 3, height: height)
                }
            }
            .frame(height: 14)
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        }
    }

    struct SectionHeading: View {
        let title: LocalizedStringKey
        var detail: LocalizedStringKey?

        var body: some View {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(title).font(TypeStyle.heading).accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail)
                        .font(TypeStyle.detail)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    struct PrimaryActionStyle: ButtonStyle {
        var large = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.colorSchemeContrast) private var contrast

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: large ? 13 : 9, style: .continuous)
            let pressed = enabled && configuration.isPressed
            return configuration.label
                .font(.system(size: large ? 16 : 13, weight: .semibold))
                .foregroundStyle(enabled ? Color.black : Color.secondary)
                .padding(.horizontal, large ? 0 : 14)
                .frame(minHeight: large ? 46 : 32)
                .background {
                    if enabled {
                        shape.fill(LinearGradient(colors: [Color(red: 0.57, green: 1, blue: 0.91), Instrument.turquoise],
                                                  startPoint: .top, endPoint: .bottom))
                    } else {
                        shape.fill(Color.primary.opacity(0.09))
                    }
                }
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.8 : 0.15))
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
                .brightness(pressed ? -0.09 : 0)
                .scaleEffect(pressed && !reducedMotion ? 0.975 : 1)
                .animation(reducedMotion ? nil : .easeOut(duration: 0.12), value: pressed)
        }
    }

    struct CopyAction: View {
        let text: String
        var title = "Copy"
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var feedback: Bool?
        @State private var revision = 0

        var body: some View {
            let ink = Instrument(scheme: scheme, contrast: contrast)
            let message = feedback.map { $0 ? "Copied" : "Copy failed" } ?? title
            Button {
                feedback = TextOutput.copyToClipboard(text)
                revision &+= 1
            } label: {
                Label(message, systemImage: feedback.map { $0 ? "checkmark" : "exclamationmark.triangle" } ?? "doc.on.doc")
                    .foregroundStyle(feedback.map { $0 ? ink.signal : ink.warning } ?? ink.caption)
            }
            .accessibilityLabel(message)
            .help(message)
            .onChange(of: text) { _ in feedback = nil }
            .task(id: revision) {
                guard feedback != nil else { return }
                do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                feedback = nil
            }
        }
    }

    struct Action: View {
        let title: LocalizedStringKey
        var prominent = false
        var role: ButtonRole?
        let perform: () -> Void

        var body: some View {
            if prominent {
                Button(title, role: role, action: perform)
                    .buttonStyle(PrimaryActionStyle())
                    .controlSize(.regular)
            } else {
                Button(title, role: role, action: perform)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        }
    }

    struct Switch: View {
        let title: LocalizedStringKey
        var detail: LocalizedStringKey?
        @Binding var isOn: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: Space.tight) {
                Toggle(title, isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                if let detail {
                    Text(detail)
                        .font(TypeStyle.detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    struct LevelSlider: View {
        let title: LocalizedStringKey
        @Binding var value: Double

        var body: some View {
            VStack(alignment: .leading, spacing: Space.tight) {
                HStack {
                    Text(title).accessibilityHidden(true)
                    Spacer(minLength: Space.related)
                    Text(value, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                }
                .font(TypeStyle.body)
                Slider(value: $value, in: 0...1) { Text(title) }
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
            }
        }
    }
}
