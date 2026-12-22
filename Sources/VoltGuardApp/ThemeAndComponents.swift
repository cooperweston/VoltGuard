import AppKit
import SwiftUI
import VoltGuardCore

// MARK: - Navigation & Preference Enums

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general = "General"
    case charging = "Charging"
    case schedules = "Schedules"
    case batteryDetails = "Battery Details"
    case maintenance = "Maintenance"
    case advanced = "Advanced"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .charging: return "bolt.batteryblock"
        case .schedules: return "calendar.badge.clock"
        case .batteryDetails: return "battery.100percent"
        case .maintenance: return "wrench.and.screwdriver"
        case .advanced: return "cpu"
        }
    }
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

// MARK: - Apple System & Liquid Glass Legible Semantic Colors

/// Uses Apple system `.green` for healthy/active states, plus high-contrast adaptive amber/red
/// and secondary text colors tuned so labels and badges stay sharp on translucent macOS 26
/// Liquid Glass popovers in both Light Mode and Dark Mode.
enum VoltGuardColors {
    static let green: Color = .green

    static let amber: Color = adaptive(
        light: (0.68, 0.25, 0.0),              // #AD4000 — crisp high-contrast amber on Light Mode glass
        lightHighContrast: (0.50, 0.16, 0.0),  // #802900
        dark: (1.0, 0.67, 0.16),               // #FFAB29 — bright warm amber on Dark Mode glass
        darkHighContrast: (1.0, 0.76, 0.30)    // #FFC24D
    )

    static let red: Color = adaptive(
        light: (0.76, 0.10, 0.10),             // #C21A1A — vivid readable red on Light Mode glass
        lightHighContrast: (0.58, 0.04, 0.04),
        dark: (1.0, 0.35, 0.32),               // #FF5952
        darkHighContrast: (1.0, 0.46, 0.44)
    )

    /// Stronger secondary label tone than `.secondary` so small metadata stays legible on Liquid Glass.
    static let secondaryText: Color = Color.primary.opacity(0.72)

    /// Readable muted tone for scale ticks, chevrons, and keyboard shortcut hints on Liquid Glass.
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

// MARK: - Restrained Apple Semantic Colors & Plain-Language Status

extension OperatingMode {
    /// Restrained macOS status color: green for healthy/charging/holding, amber for warnings/attention,
    /// accentColor for user-initiated operations, secondary for neutral states.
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

// MARK: - Locale-Aware Foundation Formatters

enum VoltGuardFormatters {
    struct WeekdayDescriptor: Identifiable {
        let weekday: Int // 1 = Sun ... 7 = Sat
        let short: String
        let full: String
        var id: Int { weekday }
    }

    /// Locale-aware weekday ordering respecting `Calendar.current.firstWeekday`
    /// and localized weekday symbols.
    static func orderedWeekdays(calendar: Calendar = .current) -> [WeekdayDescriptor] {
        let first = max(1, min(7, calendar.firstWeekday))
        let shortSyms = calendar.veryShortStandaloneWeekdaySymbols
        let fullSyms = calendar.standaloneWeekdaySymbols
        return (0..<7).map { offset in
            let wd = ((first - 1 + offset) % 7) + 1 // 1...7
            let idx = wd - 1
            let s = idx < shortSyms.count ? shortSyms[idx] : "?"
            let f = idx < fullSyms.count ? fullSyms[idx] : "Day \(wd)"
            return WeekdayDescriptor(weekday: wd, short: s, full: f)
        }
    }

    /// Formats Celsius value in the user's macOS locale temperature unit (°C or °F) without
    /// constructing a new ICU MeasurementFormatter on every call (~1 µs vs ~161 µs).
    private static func usesFahrenheit() -> Bool {
        UnitTemperature(forLocale: .current) == .fahrenheit
    }

    static func temperature(_ celsius: Double, fractionDigits: Int = 1) -> String {
        let isF = usesFahrenheit()
        let val = isF ? (celsius * 9.0 / 5.0 + 32.0) : celsius
        let unit = isF ? "°F" : "°C"
        if fractionDigits <= 0 {
            return "\(Int(val.rounded()))\(unit)"
        }
        return String(format: "%.*f%@", fractionDigits, val, unit)
    }

    /// Formats an integer temperature threshold cleanly in the user's preferred unit.
    static func temperatureThreshold(_ celsius: Double) -> String {
        temperature(celsius, fractionDigits: 0)
    }

    static func watts(_ value: Double, signed: Bool = false) -> String {
        if signed {
            if abs(value) < 0.05 {
                let zero = (0.0).formatted(.number.precision(.fractionLength(1)))
                return "\(zero) W"
            }
            let num = value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
            return "\(num) W"
        }
        let num = abs(value).formatted(.number.precision(.fractionLength(1)))
        return "\(num) W"
    }

    static func percent(_ value: Int) -> String {
        (Double(value) / 100.0).formatted(.percent.precision(.fractionLength(0)))
    }

    static func percentOneDecimal(_ value: Double) -> String {
        (value / 100.0).formatted(.percent.precision(.fractionLength(1)))
    }

    static func twoDecimal(_ value: Double, signed: Bool = false) -> String {
        if signed {
            return value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always()))
        }
        return value.formatted(.number.precision(.fractionLength(2)))
    }

    static func uptime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return Duration.seconds(clamped).formatted(.units(allowed: [.seconds], width: .abbreviated))
        } else if clamped < 3600 {
            return Duration.seconds(clamped).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
        } else if clamped < 86_400 {
            return Duration.seconds(clamped).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        } else {
            return Duration.seconds(clamped).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
        }
    }

    static func timeRemaining(_ minutes: Int?) -> String? {
        guard let mins = minutes, mins > 0, mins < 6000 else { return nil }
        return Duration.seconds(mins * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// Computes estimated minutes to reach `chargeLimitUI` when actively charging toward a custom limit.
    static func estimatedMinutesToLimit(telemetry: BatteryTelemetry, limitUI: Int) -> Int? {
        guard telemetry.isCharging, telemetry.amperageMa > 150, telemetry.maxCapacityMah > 0 else {
            return nil
        }
        guard telemetry.uiSoc < limitUI else { return nil }
        let targetMah = Double(telemetry.maxCapacityMah) * (Double(limitUI) / 100.0)
        let remainingMah = max(0, targetMah - Double(telemetry.currentCapacityMah))
        let hours = remainingMah / Double(telemetry.amperageMa)
        let mins = Int((hours * 60.0).rounded())
        return (mins > 0 && mins < 6000) ? mins : nil
    }

    /// Formats hour/minute using the user's macOS 12-hour or 24-hour clock preference.
    static func clockTime(hour: Int, minute: Int, calendar: Calendar = .current) -> String {
        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        let date = calendar.date(from: comps) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Computes the next upcoming Date when a recurring weekly schedule will fire.
    static func nextOccurrence(for schedule: ChargeSchedule, after now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard schedule.enabled, !schedule.weekdays.isEmpty else { return nil }
        var best: Date?
        for wd in schedule.weekdays where (1...7).contains(wd) {
            var comps = DateComponents()
            comps.weekday = wd
            comps.hour = schedule.hour
            comps.minute = schedule.minute
            comps.second = 0
            if let next = calendar.nextDate(after: now, matching: comps, matchingPolicy: .nextTime) {
                if best == nil || next < best! {
                    best = next
                }
            }
        }
        return best
    }

    static func relativeScheduleSummary(for schedule: ChargeSchedule, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let next = nextOccurrence(for: schedule, after: now, calendar: calendar) else { return nil }
        if calendar.isDateInToday(next) {
            return "Today at \(next.formatted(date: .omitted, time: .shortened))"
        } else if calendar.isDateInTomorrow(next) {
            return "Tomorrow at \(next.formatted(date: .omitted, time: .shortened))"
        } else {
            return next.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
    }

    static func lastRunSummary(from occurrenceKey: String?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let key = occurrenceKey else { return nil }
        let parts = key.split(separator: "-")
        guard parts.count == 5,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let hour = Int(parts[3]),
              let minute = Int(parts[4]) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        guard let date = calendar.date(from: comps) else { return nil }
        if calendar.isDateInToday(date) {
            return "Today at \(date.formatted(date: .omitted, time: .shortened))"
        } else if calendar.isDateInYesterday(date) {
            return "Yesterday at \(date.formatted(date: .omitted, time: .shortened))"
        } else {
            return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
    }

    static func weekdaySummary(_ weekdays: [Int], calendar: Calendar = .current) -> String {
        let set = Set(weekdays)
        if set.count == 7 { return "Every day" }
        if set == Set([2, 3, 4, 5, 6]) { return "Weekdays" }
        if set == Set([1, 7]) { return "Weekends" }
        let ordered = orderedWeekdays(calendar: calendar)
        let syms = calendar.shortStandaloneWeekdaySymbols
        return ordered
            .filter { set.contains($0.weekday) }
            .map { idx -> String in
                let i = idx.weekday - 1
                return i < syms.count ? syms[i] : idx.short
            }
            .joined(separator: ", ")
    }
}

// MARK: - Native Template Menu Bar Icon Renderer

enum MenuBarBatteryIconRenderer {
    private struct IconCacheKey: Hashable {
        let soc: Int
        let mode: OperatingMode
        let isUnavailable: Bool
        let isConnecting: Bool
        let limitUI: Int?
        let isLimitEnabled: Bool
    }

    @MainActor
    private static var cache: [IconCacheKey: NSImage] = [:]

    /// Renders (or returns a cached) mode-aware monochrome template icon for the macOS menu bar:
    /// - Running on battery: Apple-style vector battery silhouette tracking live SoC (0–100%).
    /// - Holding on AC: charger/plug (`powerplug.fill`).
    /// - Sailing (charge window): sail/wind (`wind`).
    /// - Charging / Top Up: lightning bolt (`bolt.fill`).
    /// - Other active/attention states: distinct SF Symbols matching each operating mode.
    @MainActor
    static func makeTemplateImage(
        soc: Int,
        mode: OperatingMode,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        let isUnavailable: Bool
        let isConnecting: Bool
        switch connectionState {
        case .unavailable:
            isUnavailable = true; isConnecting = false
        case .connecting:
            isUnavailable = false; isConnecting = true
        case .connected, .reconnecting:
            isUnavailable = false; isConnecting = false
        }
        // Only battery silhouette depends on exact soc/limit; symbol modes reuse a single cached NSImage.
        let usesSilhouette = isConnecting || (!isUnavailable && mode == .onBattery)
        let key = IconCacheKey(
            soc: usesSilhouette ? max(0, min(100, soc)) : -1,
            mode: (isUnavailable || isConnecting) ? .holdingOnAC : mode,
            isUnavailable: isUnavailable,
            isConnecting: isConnecting,
            limitUI: usesSilhouette && isLimitEnabled ? limitUI : nil,
            isLimitEnabled: usesSilhouette ? isLimitEnabled : false
        )
        if let cached = cache[key] {
            return cached
        }
        let rendered = renderTemplateImage(
            soc: soc,
            mode: mode,
            connectionState: connectionState,
            limitUI: limitUI,
            isLimitEnabled: isLimitEnabled
        )
        if cache.count > 64 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = rendered
        return rendered
    }

    private static func renderTemplateImage(
        soc: Int,
        mode: OperatingMode,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        switch connectionState {
        case .unavailable:
            if let sym = makeSymbolTemplateImage(named: "exclamationmark.triangle") {
                return sym
            }
            return makeBatterySilhouette(
                soc: soc,
                mode: mode,
                connectionState: connectionState,
                limitUI: limitUI,
                isLimitEnabled: isLimitEnabled
            )
        case .connecting:
            return makeBatterySilhouette(
                soc: soc,
                mode: mode,
                connectionState: connectionState,
                limitUI: limitUI,
                isLimitEnabled: isLimitEnabled
            )
        case .connected, .reconnecting:
            break
        }

        // Running on battery: show the crisp vector battery icon with live charge fill.
        if mode == .onBattery {
            return makeBatterySilhouette(
                soc: soc,
                mode: mode,
                connectionState: connectionState,
                limitUI: limitUI,
                isLimitEnabled: isLimitEnabled
            )
        }

        let symbolName: String = {
            switch mode {
            case .charging, .topUp:
                return "bolt.fill"
            case .holdingOnAC:
                return "powerplug.fill"
            case .pausedOnAC:
                return "pause.circle.fill"
            case .sailing:
                return "wind"
            case .heatProtected:
                return "flame.fill"
            case .discharging, .dischargingManualNeeded:
                return "arrow.down.circle.fill"
            case .calibrating:
                return "dial.medium.fill"
            case .disabled:
                return "bolt.slash"
            case .onBattery:
                return "battery.75percent"
            }
        }()

        if let sym = makeSymbolTemplateImage(named: symbolName) {
            return sym
        }

        return makeBatterySilhouette(
            soc: soc,
            mode: mode,
            connectionState: connectionState,
            limitUI: limitUI,
            isLimitEnabled: isLimitEnabled
        )
    }

    private static func makeSymbolTemplateImage(named symbolName: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return nil
        }
        image.isTemplate = true
        return image
    }

    private static func makeBatterySilhouette(
        soc: Int,
        mode: OperatingMode,
        connectionState: ConnectionState,
        limitUI: Int?,
        isLimitEnabled: Bool
    ) -> NSImage {
        let width: CGFloat = 25
        let height: CGFloat = 13
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let bodyRect = NSRect(x: 1.0, y: 1.5, width: 20.5, height: 10.0)
            let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.6, yRadius: 2.6)
            bodyPath.lineWidth = 1.15

            NSColor.labelColor.withAlphaComponent(0.92).setStroke()
            bodyPath.stroke()

            // Positive terminal nub on right
            let nubRect = NSRect(x: bodyRect.maxX + 1.0, y: bodyRect.midY - 2.0, width: 1.7, height: 4.0)
            let nubPath = NSBezierPath(roundedRect: nubRect, xRadius: 0.85, yRadius: 0.85)
            NSColor.labelColor.withAlphaComponent(0.75).setFill()
            nubPath.fill()

            switch connectionState {
            case .unavailable:
                let bar = NSBezierPath(roundedRect: NSRect(x: bodyRect.midX - 0.8, y: bodyRect.minY + 3.8, width: 1.6, height: 4.2), xRadius: 0.7, yRadius: 0.7)
                NSColor.labelColor.setFill()
                bar.fill()
                let dot = NSBezierPath(ovalIn: NSRect(x: bodyRect.midX - 0.85, y: bodyRect.minY + 1.6, width: 1.7, height: 1.7))
                dot.fill()
                return true
            case .connecting:
                let inner = bodyRect.insetBy(dx: 2.0, dy: 2.0)
                let fillRect = NSRect(x: inner.minX, y: inner.minY, width: inner.width * 0.5, height: inner.height)
                NSColor.labelColor.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.2, yRadius: 1.2).fill()
                return true
            case .connected, .reconnecting:
                break
            }

            // Proportional internal charge fill
            let clamped = max(0, min(100, soc))
            let inner = bodyRect.insetBy(dx: 1.9, dy: 1.9)
            let fillWidth = clamped == 0 ? 0 : max(1.6, inner.width * CGFloat(clamped) / 100.0)
            if fillWidth > 0 {
                let fillRect = NSRect(x: inner.minX, y: inner.minY, width: fillWidth, height: inner.height)
                NSColor.labelColor.withAlphaComponent(0.92).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.15, yRadius: 1.15).fill()
            }

            // Subtle charge-limit hairline notch when limiting below 100%
            if isLimitEnabled, let limit = limitUI, limit >= 20, limit < 100 {
                let tickX = inner.minX + inner.width * CGFloat(limit) / 100.0
                let tick = NSBezierPath(rect: NSRect(x: round(tickX) - 0.5, y: bodyRect.minY + 0.6, width: 1.0, height: 1.4))
                NSColor.labelColor.withAlphaComponent(0.6).setFill()
                tick.fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Apple-Native Visual Components

/// Single-pass, zero-`GeometryReader` battery gauge drawn via SwiftUI `Canvas`.
/// Supports true 0% empty fill, optional sailing window band, charge-limit tick marker,
/// Increase Contrast styling, and full VoiceOver accessibility semantics.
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

            // Optional sailing window band between sailingLowerFraction and limitFraction (scoped clip copy)
            if let lower = sailingLowerFraction, let upper = limitFraction, upper > lower {
                let x0 = size.width * max(0, min(1, lower))
                let x1 = size.width * max(0, min(1, upper))
                let bandRect = CGRect(x: x0, y: overhang, width: max(0, x1 - x0), height: barHeight)
                var clipped = context
                clipped.clip(to: trackPath)
                clipped.fill(Path(bandRect), with: .color(Color.accentColor.opacity(isHighContrast ? 0.25 : 0.14)))
            }

            // Proportional charge fill (true 0 width at 0%)
            if clamped > 0 {
                let fillWidth = max(barHeight * 0.65, size.width * clamped)
                let fillRect = CGRect(x: 0, y: overhang, width: min(size.width, fillWidth), height: barHeight)
                let fillPath = Path(roundedRect: fillRect, cornerRadius: radius, style: .continuous)
                context.fill(fillPath, with: .color(tint))
            }

            // Hairline outline under Increase Contrast
            if isHighContrast {
                context.stroke(trackPath, with: .color(Color.primary.opacity(0.35)), lineWidth: 1)
            }

            // Crisp charge limit marker protruding cleanly within the canvas bounds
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

/// Adaptive grouped container surface for popover modules.
/// Uses vibrancy-compatible translucent tinting so Light Mode and Dark Mode share consistent elevation.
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

/// Authentic macOS Control Center / menu extra footer row button with native hover & pressed highlight.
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
            .onHover { hovering in
                isHovering = hovering
            }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        if pressed { return Color.primary.opacity(0.13) }
        if isHovering { return Color.primary.opacity(0.08) }
        return .clear
    }
}

/// Restrained macOS pill/module action button with hover, pressed, active, disabled, and contrast support.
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

/// Small subtle preset button style (quiet until selected or hovered).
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
