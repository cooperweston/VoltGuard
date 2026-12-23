import SwiftUI

/// Battery gauge drawn via SwiftUI `Canvas` with optional sailing window band and charge-limit tick marker.
struct AppleBatteryBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 8
    var limitFraction: Double? = nil
    var sailingLowerFraction: Double? = nil
    var accessibilityTitle: String = "Battery level"
    var accessibilityText: String = ""

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isHighContrast = contrast == .increased
        let overhang: CGFloat = 2.0
        Canvas(rendersAsynchronously: false) { context, size in
            let clamped = max(0, min(1, fraction))
            let barHeight = max(2, size.height - overhang * 2)
            let radius = barHeight / 2.0
            let barRect = CGRect(x: 0, y: overhang, width: size.width, height: barHeight)
            let trackPath = Path(roundedRect: barRect, cornerRadius: radius, style: .continuous)

            context.fill(trackPath, with: .color(Color.primary.opacity(isHighContrast ? 0.18 : 0.09)))

            if let lower = sailingLowerFraction, let upper = limitFraction, upper > lower {
                let x0 = size.width * max(0, min(1, lower))
                let x1 = size.width * max(0, min(1, upper))
                let bandRect = CGRect(x: x0, y: overhang, width: max(0, x1 - x0), height: barHeight)
                var clipped = context
                clipped.clip(to: trackPath)
                clipped.fill(Path(bandRect), with: .color(Color.accentColor.opacity(isHighContrast ? 0.25 : 0.14)))
            }

            if clamped > 0 {
                let fillWidth = max(barHeight * 0.65, size.width * clamped)
                let fillRect = CGRect(x: 0, y: overhang, width: min(size.width, fillWidth), height: barHeight)
                let fillPath = Path(roundedRect: fillRect, cornerRadius: radius, style: .continuous)
                context.fill(fillPath, with: .color(tint))
            }

            if isHighContrast {
                context.stroke(trackPath, with: .color(Color.primary.opacity(0.35)), lineWidth: 1)
            }

            if let marker = limitFraction {
                let m = max(0, min(1, marker))
                let x = max(1, min(size.width - 3, size.width * m - 1))
                let markerRect = CGRect(x: x, y: 0.5, width: 2, height: size.height - 1.0)
                context.fill(
                    Path(roundedRect: markerRect, cornerRadius: 1, style: .continuous),
                    with: .color(Color.primary.opacity(isHighContrast ? 0.95 : 0.72))
                )
            }
        }
        .frame(height: height + overhang * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityText.isEmpty ? VoltGuardFormatters.percent(Int((max(0, min(1, fraction)) * 100).rounded())) : accessibilityText)
    }
}

struct AppleGroupSurface<Content: View>: View {
    private let padding: CGFloat
    private let tint: Color?
    private let content: Content

    @Environment(\.colorSchemeContrast) private var contrast

    init(padding: CGFloat = 12, tint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        let isHighContrast = contrast == .increased
        let fillColor: Color = {
            if let tint {
                return tint.opacity(isHighContrast ? 0.16 : 0.10)
            }
            return Color.primary.opacity(isHighContrast ? 0.08 : 0.045)
        }()
        let borderColor: Color = {
            if let tint {
                return tint.opacity(isHighContrast ? 0.55 : 0.25)
            }
            return Color.primary.opacity(isHighContrast ? 0.28 : 0.075)
        }()

        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: isHighContrast ? 1 : 0.75)
                    )
            )
    }
}

struct PopoverMenuRowButtonStyle: ButtonStyle {
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor(pressed: configuration.isPressed))
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .onHover { isHovering = $0 }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        if pressed { return Color.primary.opacity(0.13) }
        if isHovering { return Color.primary.opacity(0.08) }
        return .clear
    }
}

struct AppleModuleButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var activeTint: Color = .accentColor

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let isHighContrast = contrast == .increased
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fillColor(pressed: configuration.isPressed, highContrast: isHighContrast))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(borderColor(highContrast: isHighContrast), lineWidth: isHighContrast ? 1 : 0.5)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.42)
            .onHover { isHovering = $0 }
    }

    private func fillColor(pressed: Bool, highContrast: Bool) -> Color {
        if isActive {
            return pressed ? activeTint.opacity(0.82) : activeTint
        }
        if pressed { return Color.primary.opacity(0.14) }
        if isHovering { return Color.primary.opacity(0.10) }
        return Color.primary.opacity(highContrast ? 0.11 : 0.06)
    }

    private func borderColor(highContrast: Bool) -> Color {
        if isActive { return activeTint.opacity(highContrast ? 1.0 : 0.6) }
        return Color.primary.opacity(highContrast ? 0.35 : 0.08)
    }
}

struct ApplePresetChipButtonStyle: ButtonStyle {
    var isSelected: Bool

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let isHighContrast = contrast == .increased
        configuration.label
            .font(.caption.weight(isSelected ? .semibold : .medium))
            .monospacedDigit()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? (configuration.isPressed ? Color.accentColor.opacity(0.85) : Color.accentColor)
                            : (configuration.isPressed
                                ? Color.primary.opacity(0.13)
                                : (isHovering ? Color.primary.opacity(0.09) : Color.primary.opacity(isHighContrast ? 0.09 : 0.045)))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.clear : Color.primary.opacity(isHighContrast ? 0.30 : 0.06),
                                lineWidth: isHighContrast ? 1 : 0.5
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.42)
            .onHover { isHovering = $0 }
    }
}
