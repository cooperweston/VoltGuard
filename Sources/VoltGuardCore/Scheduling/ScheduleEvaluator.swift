import Foundation

internal enum ScheduleEvaluator {
    static func dateComponents(
        for date: Date,
        calendar: Calendar
    ) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, weekday: Int)? {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        guard let y = comps.year, let mo = comps.month, let d = comps.day,
              let h = comps.hour, let mi = comps.minute, let w = comps.weekday else {
            return nil
        }
        return (y, mo, d, h, mi, w)
    }

    static func formatMinuteKey(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> String {
        String(format: "%04d-%02d-%02d-%02d-%02d", max(0, min(9999, year)), month, day, hour, minute)
    }

    static func applySchedulesIfNeeded(
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        now: Date,
        calendar: Calendar
    ) {
        guard let nowComps = dateComponents(for: now, calendar: calendar) else { return }
        let currentMinuteKey = formatMinuteKey(
            year: nowComps.year, month: nowComps.month, day: nowComps.day,
            hour: nowComps.hour, minute: nowComps.minute
        )

        let prevEval = state.lastScheduleEvaluationAt
        let nowMinuteIdx = Int64(floor(now.timeIntervalSince1970 / 60.0))
        let prevMinuteIdx = prevEval.map { Int64(floor($0.timeIntervalSince1970 / 60.0)) }
        defer {
            state.lastScheduleMinuteKey = currentMinuteKey
            state.lastScheduleEvaluationAt = now
        }

        if currentMinuteKey == state.lastScheduleMinuteKey && prevMinuteIdx == nowMinuteIdx {
            return
        }

        var modified = false

        // Catch up missed non-disruptive schedules across sleep gaps (bounded to the last 24 hours).
        if let prevMinuteIdx, nowMinuteIdx - prevMinuteIdx >= 2 {
            let minAllowedMinute = nowMinuteIdx - 1_440
            let startMinute = max(prevMinuteIdx + 1, minAllowedMinute)
            let endMinute = nowMinuteIdx - 1
            if startMinute <= endMinute {
                let topUpCatchUpCutoffSec = now.timeIntervalSince1970 - 7_200
                let searchAnchor = Date(timeIntervalSince1970: Double(startMinute * 60) - 1.0)

                struct MissedEvent {
                    let minuteIdx: Int64
                    let scheduleOrder: Int
                    let key: String
                    let schedule: ChargeSchedule
                }
                var missed: [MissedEvent] = []
                for (schedIdx, schedule) in config.schedules.enumerated() where schedule.enabled {
                    // Never retroactively launch multi-hour calibration after sleep.
                    if schedule.action == .startCalibration { continue }
                    var seenMinuteIdxs = Set<Int64>()
                    for wd in schedule.weekdays where (1...7).contains(wd) {
                        let target = DateComponents(
                            hour: schedule.hour,
                            minute: schedule.minute,
                            second: 0,
                            weekday: wd
                        )
                        // Enumerate both .first and .last with .strict matching so spring-forward
                        // nonexistent local times are skipped and repeated fall-back hours are handled.
                        for repeatPolicy: Calendar.RepeatedTimePolicy in [.first, .last] {
                            calendar.enumerateDates(
                                startingAfter: searchAnchor,
                                matching: target,
                                matchingPolicy: .strict,
                                repeatedTimePolicy: repeatPolicy,
                                direction: .forward
                            ) { matchDate, _, stop in
                                guard let fireDate = matchDate else {
                                    stop = true
                                    return
                                }
                                let fireSec = fireDate.timeIntervalSince1970
                                let fireMinuteIdx = Int64(floor(fireSec / 60.0))
                                if fireMinuteIdx > endMinute {
                                    stop = true
                                    return
                                }
                                guard fireMinuteIdx >= startMinute else { return }
                                guard seenMinuteIdxs.insert(fireMinuteIdx).inserted else { return }
                                if schedule.action == .topUp && fireSec < topUpCatchUpCutoffSec {
                                    return
                                }
                                guard let c = dateComponents(for: fireDate, calendar: calendar) else { return }
                                let key = formatMinuteKey(
                                    year: c.year, month: c.month, day: c.day,
                                    hour: c.hour, minute: c.minute
                                )
                                missed.append(MissedEvent(
                                    minuteIdx: fireMinuteIdx,
                                    scheduleOrder: schedIdx,
                                    key: key,
                                    schedule: schedule
                                ))
                            }
                        }
                    }
                }

                if missed.count > 1 {
                    missed.sort {
                        if $0.minuteIdx != $1.minuteIdx { return $0.minuteIdx < $1.minuteIdx }
                        return $0.scheduleOrder < $1.scheduleOrder
                    }
                }

                for ev in missed {
                    let schedId = ev.schedule.id.uuidString
                    if state.lastFiredScheduleOccurrences[schedId] == ev.key { continue }
                    executeSchedule(ev.schedule, config: &config, state: &state, now: now)
                    state.lastFiredScheduleOccurrences[schedId] = ev.key
                    modified = true
                }
            }
        }

        for schedule in config.schedules where schedule.enabled {
            guard schedule.hour == nowComps.hour,
                  schedule.minute == nowComps.minute,
                  schedule.weekdays.contains(nowComps.weekday) else {
                continue
            }
            let schedId = schedule.id.uuidString
            if state.lastFiredScheduleOccurrences[schedId] == currentMinuteKey {
                continue
            }
            if schedule.action == .startCalibration && config.calibration.isActive {
                state.lastFiredScheduleOccurrences[schedId] = currentMinuteKey
                continue
            }
            executeSchedule(schedule, config: &config, state: &state, now: now)
            state.lastFiredScheduleOccurrences[schedId] = currentMinuteKey
            modified = true
        }

        if modified {
            config = config.clamped()
        }
    }

    static func executeSchedule(
        _ schedule: ChargeSchedule,
        config: inout VoltGuardConfig,
        state: inout ControllerRuntimeState,
        now: Date
    ) {
        switch schedule.action {
        case .setLimit:
            if let limit = schedule.limitValue {
                if limit > config.chargeLimitUI {
                    state.sailingHolding = false
                }
                config.chargeLimitUI = limit
            }
            config.topUpActive = false
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .topUp:
            config.topUpActive = true
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .startCalibration:
            let hold = schedule.holdDurationSeconds
                ?? (config.calibration.holdDurationSeconds > 0
                    ? config.calibration.holdDurationSeconds
                    : VoltGuardConfig.Limits.defaultCalibrationHoldSeconds)
            config.calibration = CalibrationState(
                phase: .chargingTo100,
                phaseStartedAt: now,
                holdDurationSeconds: hold,
                needsManualUnplug: false,
                needsManualPlugIn: false
            )
            config.topUpActive = false
            config.pauseChargingActive = false
            config.dischargeTargetUI = nil
        case .enableSailing:
            config.sailingModeEnabled = true
        case .disableSailing:
            config.sailingModeEnabled = false
        }
    }
}
