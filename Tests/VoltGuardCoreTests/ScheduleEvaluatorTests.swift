import Foundation
import XCTest
@testable import VoltGuardCore

final class ScheduleEvaluatorTests: XCTestCase {
    private let controller = BatteryController()

    func testScheduleTriggeringAndPerMinuteDeduplication() {
        let calendar = CoreTestSupport.utcCalendar()
        let monday830 = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 21, hour: 8, minute: 30, second: 5
        ))!
        XCTAssertEqual(calendar.component(.weekday, from: monday830), 2)

        let topUpSchedule = ChargeSchedule(
            name: "Morning Top Up",
            enabled: true,
            weekdays: [2],
            hour: 8,
            minute: 30,
            action: .topUp
        )
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            topUpActive: false,
            schedules: [topUpSchedule]
        )

        let first = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: monday830,
            calendar: calendar
        )
        XCTAssertTrue(first.updatedConfig.topUpActive)
        XCTAssertEqual(first.mode, .topUp)
        XCTAssertEqual(first.targetBclm, 100)
        XCTAssertEqual(first.updatedState.lastScheduleMinuteKey, "2026-12-21-08-30")

        var manuallyCancelledConfig = first.updatedConfig
        manuallyCancelledConfig.topUpActive = false
        let second = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: manuallyCancelledConfig,
            state: first.updatedState,
            ch0jCapability: .restrictedByOS,
            now: monday830.addingTimeInterval(35),
            calendar: calendar
        )
        XCTAssertFalse(second.updatedConfig.topUpActive)
        XCTAssertEqual(second.mode, .charging)
        XCTAssertEqual(second.targetBclm, 77)

        let third = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: manuallyCancelledConfig,
            state: second.updatedState,
            ch0jCapability: .restrictedByOS,
            now: monday830.addingTimeInterval(60),
            calendar: calendar
        )
        XCTAssertFalse(third.updatedConfig.topUpActive)
        XCTAssertEqual(third.updatedState.lastScheduleMinuteKey, "2026-12-21-08-31")
    }

    func testScheduleWakeCatchUpAndCalibrationSafety() {
        let calendar = CoreTestSupport.utcCalendar()
        let beforeSleep = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 7, minute: 50, second: 0))!
        let afterWake = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 30, second: 0))!

        let limitSchedule = ChargeSchedule(
            name: "Workday 75%",
            enabled: true,
            weekdays: [2],
            hour: 8,
            minute: 0,
            action: .setLimit,
            limitValue: 75
        )
        let calSchedule = ChargeSchedule(
            name: "Weekly Cal",
            enabled: true,
            weekdays: [2],
            hour: 8,
            minute: 10,
            action: .startCalibration
        )

        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [limitSchedule, calSchedule])
        let prevState = ControllerRuntimeState(
            lastScheduleMinuteKey: "2026-12-21-07-50",
            lastScheduleEvaluationAt: beforeSleep
        )

        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, externalConnected: true, isCharging: true),
            config: cfg,
            state: prevState,
            ch0jCapability: .restrictedByOS,
            now: afterWake,
            calendar: calendar
        )
        XCTAssertEqual(decision.updatedConfig.chargeLimitUI, 75)
        XCTAssertFalse(decision.updatedConfig.calibration.isActive)
        XCTAssertEqual(decision.updatedState.lastFiredScheduleOccurrences[limitSchedule.id.uuidString], "2026-12-21-08-00")
    }

    func testScheduleCatchUpHandles62SecondGapAndNewlyEnabledSchedules() {
        let calendar = CoreTestSupport.utcCalendar()
        let tBefore = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 7, minute: 59, second: 59))!
        let tAfter = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 1, second: 1))!

        let sched = ChargeSchedule(
            name: "Morning 70%",
            enabled: true,
            weekdays: [2],
            hour: 8,
            minute: 0,
            action: .setLimit,
            limitValue: 70
        )
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [sched])
        let prevState = ControllerRuntimeState(
            lastScheduleMinuteKey: "2026-12-21-07-59",
            lastScheduleEvaluationAt: tBefore
        )

        let caughtUp = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: cfg,
            state: prevState,
            ch0jCapability: .restrictedByOS,
            now: tAfter,
            calendar: calendar
        )
        XCTAssertEqual(caughtUp.updatedConfig.chargeLimitUI, 70)

        let tDisabledTick = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 59, second: 50))!
        let tEnableTick = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 0, second: 0))!
        var disabledSched = sched
        disabledSched.enabled = false
        let disabledCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [disabledSched])
        let tickWhileDisabled = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: disabledCfg,
            state: ControllerRuntimeState(lastScheduleEvaluationAt: tBefore),
            ch0jCapability: .restrictedByOS,
            now: tDisabledTick,
            calendar: calendar
        )
        XCTAssertEqual(tickWhileDisabled.updatedState.lastScheduleEvaluationAt, tDisabledTick)

        let enabledCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [sched])
        let afterEnable = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: enabledCfg,
            state: tickWhileDisabled.updatedState,
            ch0jCapability: .restrictedByOS,
            now: tEnableTick,
            calendar: calendar
        )
        XCTAssertEqual(afterEnable.updatedConfig.chargeLimitUI, 80)
    }

    func testScheduleRaisingLimitExitsSailingHold() {
        let calendar = CoreTestSupport.utcCalendar()
        let raiseTime = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 0, second: 0))!
        let weekday = calendar.component(.weekday, from: raiseTime)
        let schedule = ChargeSchedule(
            name: "Morning 90%",
            enabled: true,
            weekdays: [weekday],
            hour: 8,
            minute: 0,
            action: .setLimit,
            limitValue: 90
        )

        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 30,
            schedules: [schedule]
        )
        let state = ControllerRuntimeState(
            sailingHolding: true,
            lastScheduleMinuteKey: "2026-12-21-07-59",
            lastScheduleEvaluationAt: raiseTime.addingTimeInterval(-60)
        )

        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 79, externalConnected: true, isCharging: true),
            config: config,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: raiseTime,
            calendar: calendar
        )

        XCTAssertEqual(decision.updatedConfig.chargeLimitUI, 90)
        XCTAssertFalse(decision.updatedState.sailingHolding)
        XCTAssertEqual(decision.targetBclm, 87)
        XCTAssertEqual(decision.mode, .charging)
    }

    func testScheduleCatchUpHandlesDSTSpringForwardAndFallBack() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        let springSched = ChargeSchedule(
            name: "Spring Nonexistent",
            enabled: true,
            weekdays: [1],
            hour: 2,
            minute: 30,
            action: .setLimit,
            limitValue: 65
        )
        let springCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [springSched])
        let tel = CoreTestSupport.makeTelemetry(uiSoc: 70, rawSoc: 67, externalConnected: true)
        let beforeSpring = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 55)))
        let afterSpring = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 3, minute: 35)))

        let s0 = controller.evaluate(
            telemetry: tel, config: springCfg, state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS, now: beforeSpring, calendar: cal
        )
        let s1 = controller.evaluate(
            telemetry: tel, config: s0.updatedConfig, state: s0.updatedState,
            ch0jCapability: .restrictedByOS, now: afterSpring, calendar: cal
        )
        XCTAssertEqual(s1.updatedConfig.chargeLimitUI, 80)

        let fallSched = ChargeSchedule(
            name: "Fall Repeated",
            enabled: true,
            weekdays: [1],
            hour: 1,
            minute: 30,
            action: .setLimit,
            limitValue: 60
        )
        let fallCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [fallSched])
        let utcFmt = ISO8601DateFormatter()
        let sleepDuringFallBack = try XCTUnwrap(utcFmt.date(from: "2026-11-01T05:45:00Z"))
        let wakeAfterFallBack = try XCTUnwrap(utcFmt.date(from: "2026-11-01T07:15:00Z"))

        let f0 = controller.evaluate(
            telemetry: tel, config: fallCfg, state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS, now: sleepDuringFallBack, calendar: cal
        )
        XCTAssertEqual(f0.updatedConfig.chargeLimitUI, 80)
        let f1 = controller.evaluate(
            telemetry: tel, config: f0.updatedConfig, state: f0.updatedState,
            ch0jCapability: .restrictedByOS, now: wakeAfterFallBack, calendar: cal
        )
        XCTAssertEqual(f1.updatedConfig.chargeLimitUI, 60)

        let first0115EDT = try XCTUnwrap(utcFmt.date(from: "2026-11-01T05:15:00Z"))
        let second0115EST = try XCTUnwrap(utcFmt.date(from: "2026-11-01T06:15:00Z"))
        let g0 = controller.evaluate(
            telemetry: tel, config: fallCfg, state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS, now: first0115EDT, calendar: cal
        )
        XCTAssertEqual(g0.updatedConfig.chargeLimitUI, 80)
        let g1 = controller.evaluate(
            telemetry: tel, config: g0.updatedConfig, state: g0.updatedState,
            ch0jCapability: .restrictedByOS, now: second0115EST, calendar: cal
        )
        XCTAssertEqual(g1.updatedConfig.chargeLimitUI, 60)
    }

    func testAllFiveScheduleActionsExecuteOnExactMinute() {
        let cal = CoreTestSupport.utcCalendar()
        let t = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 0, second: 1))!
        let tel = CoreTestSupport.makeTelemetry(uiSoc: 70, externalConnected: true)

        let actions: [(ChargeSchedule, (ControllerDecision) -> Void)] = [
            (
                ChargeSchedule(name: "Limit", enabled: true, weekdays: [2], hour: 9, minute: 0, action: .setLimit, limitValue: 65),
                { XCTAssertEqual($0.updatedConfig.chargeLimitUI, 65) }
            ),
            (
                ChargeSchedule(name: "TopUp", enabled: true, weekdays: [2], hour: 9, minute: 0, action: .topUp),
                { XCTAssertTrue($0.updatedConfig.topUpActive) }
            ),
            (
                ChargeSchedule(name: "EnableSail", enabled: true, weekdays: [2], hour: 9, minute: 0, action: .enableSailing),
                { XCTAssertTrue($0.updatedConfig.sailingModeEnabled) }
            ),
            (
                ChargeSchedule(name: "DisableSail", enabled: true, weekdays: [2], hour: 9, minute: 0, action: .disableSailing),
                { XCTAssertFalse($0.updatedConfig.sailingModeEnabled) }
            ),
            (
                ChargeSchedule(name: "Cal", enabled: true, weekdays: [2], hour: 9, minute: 0, action: .startCalibration, holdDurationSeconds: 900),
                {
                    XCTAssertEqual($0.updatedConfig.calibration.phase, .chargingTo100)
                    XCTAssertEqual($0.updatedConfig.calibration.holdDurationSeconds, 900)
                }
            ),
        ]

        for (sched, verify) in actions {
            var cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, sailingModeEnabled: sched.action == .disableSailing, schedules: [sched])
            cfg = cfg.clamped()
            let d = controller.evaluate(
                telemetry: tel,
                config: cfg,
                state: ControllerRuntimeState(lastScheduleEvaluationAt: t.addingTimeInterval(-30)),
                ch0jCapability: .restrictedByOS,
                now: t,
                calendar: cal
            )
            verify(d)
        }
    }

    func testScheduleDoesNotFireOnNonMatchingWeekdayOrWhileDisabled() {
        let cal = CoreTestSupport.utcCalendar()
        let monday = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 0, second: 0))!
        let tuesdayOnly = ChargeSchedule(
            name: "Tuesday 60%",
            enabled: true,
            weekdays: [3],
            hour: 8,
            minute: 0,
            action: .setLimit,
            limitValue: 60
        )
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [tuesdayOnly])
        let d1 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70),
            config: cfg,
            state: ControllerRuntimeState(lastScheduleEvaluationAt: monday.addingTimeInterval(-60)),
            ch0jCapability: .restrictedByOS,
            now: monday,
            calendar: cal
        )
        XCTAssertEqual(d1.updatedConfig.chargeLimitUI, 80)

        var disabledApp = cfg
        disabledApp.enabled = false
        disabledApp.schedules = [ChargeSchedule(name: "Mon 60%", enabled: true, weekdays: [2], hour: 8, minute: 0, action: .setLimit, limitValue: 60)]
        let d2 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70),
            config: disabledApp,
            state: ControllerRuntimeState(lastScheduleEvaluationAt: monday.addingTimeInterval(-60)),
            ch0jCapability: .restrictedByOS,
            now: monday,
            calendar: cal
        )
        XCTAssertEqual(d2.updatedConfig.chargeLimitUI, 80)
        XCTAssertEqual(d2.mode, .disabled)
    }

    func testOverlappingSchedulesApplyInOrderWithLatestWinningLimit() {
        let cal = CoreTestSupport.utcCalendar()
        let t = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 30, second: 0))!
        let s1 = ChargeSchedule(name: "First 65%", enabled: true, weekdays: [2], hour: 8, minute: 0, action: .setLimit, limitValue: 65)
        let s2 = ChargeSchedule(name: "Second 90%", enabled: true, weekdays: [2], hour: 8, minute: 15, action: .setLimit, limitValue: 90)
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [s1, s2])
        let state = ControllerRuntimeState(lastScheduleEvaluationAt: t.addingTimeInterval(-3600))
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t,
            calendar: cal
        )
        XCTAssertEqual(d.updatedConfig.chargeLimitUI, 90)
        XCTAssertEqual(d.updatedState.lastFiredScheduleOccurrences[s1.id.uuidString], "2026-12-21-08-00")
        XCTAssertEqual(d.updatedState.lastFiredScheduleOccurrences[s2.id.uuidString], "2026-12-21-08-15")
    }
}
