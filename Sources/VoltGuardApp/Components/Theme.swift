import AppKit
import SwiftUI
import VoltGuardCore

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general = "General"
    case charging = "Charging"
    case batteryDetails = "Battery Details"
    case advanced = "Advanced"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .charging: return "bolt.batteryblock"
        case .batteryDetails: return "battery.100percent"
        case .advanced: return "cpu"
        }
    }
}

enum AdvancedSubSection: String, CaseIterable, Identifiable, Hashable {
    case hardware = "Hardware & Diagnostics"
    case schedules = "Schedules"
    case maintenance = "Calibration & Discharge"

    var id: String { rawValue }
}

enum MenuBarPowerMetric: String, CaseIterable, Identifiable {
    case auto = "auto"
    case battery = "battery"
    case adapter = "adapter"
    case system = "system"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto (active flow)"
        case .battery: return "Battery power"
        case .adapter: return "Adapter input"
        case .system: return "System load"
        }
    }
}

enum ConnectionState: Equatable {
    case connecting
    case connected
    case reconnecting(lastUpdated: Date)
    case unavailable(message: String)

    var isConnected: Bool {
        switch self {
        case .connected, .reconnecting:
            return true
        case .connecting, .unavailable:
            return false
        }
    }
}

/// Adaptive semantic colors tuned for legibility on translucent macOS popovers
/// in both Light Mode and Dark Mode (including Increase Contrast).
enum VoltGuardColors {
    static let green: Color = .green

    static let amber: Color = adaptive(
        light: (0.68, 0.25, 0.0),
        lightHighContrast: (0.50, 0.16, 0.0),
        dark: (1.0, 0.67, 0.16),
        darkHighContrast: (1.0, 0.76, 0.30)
    )

    static let red: Color = adaptive(
        light: (0.76, 0.10, 0.10),
        lightHighContrast: (0.58, 0.04, 0.04),
        dark: (1.0, 0.35, 0.32),
        darkHighContrast: (1.0, 0.46, 0.44)
    )

    static let secondaryText: Color = Color.primary.opacity(0.72)
    static let mutedText: Color = Color.primary.opacity(0.55)

    private static func adaptive(
        light: (CGFloat, CGFloat, CGFloat),
        lightHighContrast: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat),
        darkHighContrast: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .darkAqua,
                .vibrantDark,
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastVibrantDark,
                .aqua,
                .vibrantLight,
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastVibrantLight,
            ])
            let isDark: Bool
            let isHighContrast: Bool
            switch match {
            case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
                isDark = true
                isHighContrast = true
            case .darkAqua, .vibrantDark:
                isDark = true
                isHighContrast = false
            case .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight:
                isDark = false
                isHighContrast = true
            default:
                isDark = false
                isHighContrast = false
            }
            let c = isDark
                ? (isHighContrast ? darkHighContrast : dark)
                : (isHighContrast ? lightHighContrast : light)
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1.0)
        })
    }
}

extension OperatingMode {
    var statusTint: Color {
        switch self {
        case .charging, .holdingOnAC, .sailing, .topUp:
            return VoltGuardColors.green
        case .heatProtected, .dischargingManualNeeded:
            return VoltGuardColors.amber
        case .discharging, .calibrating:
            return .accentColor
        case .pausedOnAC, .onBattery, .disabled:
            return .secondary
        }
    }

    var shortStatusTitle: String {
        switch self {
        case .disabled: return "VoltGuard off"
        case .onBattery: return "On battery"
        case .charging: return "Charging"
        case .holdingOnAC: return "On power adapter"
        case .sailing: return "Charge window active"
        case .pausedOnAC: return "Charging paused"
        case .topUp: return "Charging to 100%"
        case .heatProtected: return "Paused — battery warm"
        case .discharging: return "Discharging"
        case .dischargingManualNeeded: return "Unplug to discharge"
        case .calibrating: return "Calibrating battery"
        }
    }

    var batteryBarTint: Color {
        switch self {
        case .heatProtected, .dischargingManualNeeded:
            return VoltGuardColors.amber
        case .charging, .topUp, .holdingOnAC, .sailing:
            return VoltGuardColors.green
        case .discharging, .calibrating:
            return .accentColor
        case .pausedOnAC, .onBattery, .disabled:
            return .primary
        }
    }
}

extension CH0JCapability {
    var displayLabel: String {
        switch self {
        case .supported: return "Supported"
        case .restrictedByOS: return "Restricted by macOS"
        case .notPresent: return "Not available"
        case .unknown: return "Unknown"
        }
    }

    var tintColor: Color {
        switch self {
        case .supported: return VoltGuardColors.green
        case .restrictedByOS: return VoltGuardColors.amber
        case .notPresent, .unknown: return .secondary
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

    var shortTitle: String {
        switch self {
        case .idle: return "Idle"
        case .chargingTo100: return "Charging to 100%"
        case .holdingAt100First: return "Holding at 100%"
        case .dischargingTo15: return "Discharging to 15%"
        case .holdingAt15: return "Holding at 15%"
        case .rechargingTo100: return "Recharging to 100%"
        case .holdingAt100Final: return "Final hold at 100%"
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
