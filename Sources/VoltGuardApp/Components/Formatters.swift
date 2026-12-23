import Foundation
import VoltGuardCore

enum VoltGuardFormatters {
    struct WeekdayDescriptor: Identifiable {
        let weekday: Int // 1 = Sun ... 7 = Sat
        let short: String
        let full: String
        var id: Int { weekday }
    }

    static func orderedWeekdays(calendar: Calendar = .current) -> [WeekdayDescriptor] {
        let first = max(1, min(7, calendar.firstWeekday))
        let shortSyms = calendar.veryShortStandaloneWeekdaySymbols
        let fullSyms = calendar.standaloneWeekdaySymbols
        return (0..<7).map { offset in
            let wd = ((first - 1 + offset) % 7) + 1
            let idx = wd - 1
            let s = idx < shortSyms.count ? shortSyms[idx] : "?"
            let f = idx < fullSyms.count ? fullSyms[idx] : "Day \(wd)"
            return WeekdayDescriptor(weekday: wd, short: s, full: f)
        }
    }

    private static func usesFahrenheit() -> Bool {
        UnitTemperature(forLocale: .current) == .fahrenheit
    }

    /// Formats Celsius in the user's locale unit (°C or °F) with locale-aware decimal formatting.
    static func temperature(_ celsius: Double, fractionDigits: Int = 1) -> String {
        let isF = usesFahrenheit()
        let val = isF ? (celsius * 9.0 / 5.0 + 32.0) : celsius
        let unit = isF ? "°F" : "°C"
        let formatted = val.formatted(.number.precision(.fractionLength(max(0, fractionDigits))))
        return "\(formatted)\(unit)"
    }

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

    static func clockTime(hour: Int, minute: Int, calendar: Calendar = .current) -> String {
        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        let date = calendar.date(from: comps) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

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
