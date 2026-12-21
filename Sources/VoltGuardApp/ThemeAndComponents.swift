import SwiftUI
import VoltGuardCore

enum AppTab: String, CaseIterable, Identifiable {
    case controls = "Controls"
    case telemetry = "Telemetry"
    case schedules = "Schedules"
    case settings = "Settings"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .controls: return "slider.horizontal.3"
        case .telemetry: return "waveform.path.ecg"
        case .schedules: return "calendar.badge.clock"
        case .settings: return "gearshape"
        }
    }
}

extension OperatingMode {
    var accentColor: Color {
        switch self {
        case .holdingOnAC, .sailing, .pausedOnAC:
            return .green
        case .charging:
            return .blue
        case .topUp, .heatProtected:
            return .orange
        case .calibrating:
            return .purple
        case .discharging, .dischargingManualNeeded:
            return .red
        case .onBattery:
            return .teal
        case .disabled:
            return .secondary
        }
    }

    var shortBadgeTitle: String {
        switch self {
        case .disabled: return "Disabled"
        case .onBattery: return "On Battery"
        case .charging: return "Charging"
        case .holdingOnAC: return "Wall Power"
        case .sailing: return "Sailing"
        case .pausedOnAC: return "Paused (AC)"
        case .topUp: return "Top Up 100%"
        case .heatProtected: return "Heat Guard"
        case .discharging: return "Discharging"
        case .dischargingManualNeeded: return "Unplug Needed"
        case .calibrating: return "Calibrating"
        }
    }

    var menuBarSymbol: String {
        switch self {
        case .charging, .topUp:
            return "bolt.fill"
        case .holdingOnAC, .pausedOnAC:
            return "powerplug.fill"
        case .sailing:
            return "wind"
        case .heatProtected:
            return "flame.fill"
        case .discharging, .dischargingManualNeeded:
            return "arrow.down.circle.fill"
        case .calibrating:
            return "dial.medium.fill"
        case .onBattery:
            return "battery.75percent"
        case .disabled:
            return "bolt.slash"
        }
    }
}

extension CH0JCapability {
    var displayLabel: String {
        switch self {
        case .supported: return "Supported"
        case .restrictedByOS: return "Restricted by macOS"
        case .notPresent: return "Not Present"
        case .unknown: return "Unknown"
        }
    }

    var tintColor: Color {
        switch self {
        case .supported: return .green
        case .restrictedByOS: return .orange
        case .notPresent: return .secondary
        case .unknown: return .secondary
        }
    }
}

extension CalibrationPhase {
    var stepIndex: Int {
        switch self {
        case .idle: return 0
        case .chargingTo100: return 1
        case .holdingAt100First: return 2
        case .dischargingTo15: return 3
        case .holdingAt15: return 4
        case .rechargingTo100: return 5
        case .holdingAt100Final: return 6
        }
    }

    var isHoldPhase: Bool {
        switch self {
        case .holdingAt100First, .holdingAt15, .holdingAt100Final:
            return true
        default:
            return false
        }
    }
}

enum VoltGuardFormatters {
    /// Monday-first order matching UI badges: M T W T F S S
    /// Calendar weekday numbers: 1 = Sunday ... 7 = Saturday
    static let orderedWeekdays: [(weekday: Int, short: String, full: String)] = [
        (2, "M", "Mon"),
        (3, "T", "Tue"),
        (4, "W", "Wed"),
        (5, "T", "Thu"),
        (6, "F", "Fri"),
        (7, "S", "Sat"),
        (1, "S", "Sun"),
    ]

    static func watts(_ value: Double, signed: Bool = false) -> String {
        if signed {
            if abs(value) < 0.05 { return "0.0 W" }
            return String(format: "%+.1f W", value)
        }
        return String(format: "%.1f W", abs(value))
    }

    static func tempC(_ value: Double) -> String {
        String(format: "%.1f°C", value)
    }

    static func uptime(_ seconds: Int) -> String {
        guard seconds >= 0 else { return "0s" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if days > 0 {
            return "\(days)d \(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else if minutes > 0 {
            return "\(minutes)m \(secs)s"
        } else {
            return "\(secs)s"
        }
    }

    static func timeRemaining(_ minutes: Int?) -> String? {
        guard let mins = minutes, mins > 0, mins < 6000 else { return nil }
        let h = mins / 60
        let m = mins % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }

    static func clockTime(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }
}

struct VGCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct ModeBadgePill: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .foregroundStyle(color)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(0.14))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(color.opacity(0.28), lineWidth: 0.75)
        )
    }
}

struct CardSectionHeader: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }
}
