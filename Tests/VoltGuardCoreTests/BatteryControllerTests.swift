import Foundation
import XCTest
@testable import VoltGuardCore

final class BatteryControllerTests: XCTestCase {
    private let controller = BatteryController()

    private func makeTelemetry(
        uiSoc: Int = 80,
        temperatureC: Double = 32.0,
        externalConnected: Bool = true,
        isCharging: Bool = false,
        fullyCharged: Bool = false
    ) -> BatteryTelemetry {
        BatteryTelemetry(
            uiSoc: uiSoc,
            rawSoc: max(0, uiSoc - 3),
            temperatureC: temperatureC,
            externalConnected: externalConnected,
            isCharging: isCharging,
            fullyCharged: fullyCharged
        )
    }

    // MARK: - SMC Layout & Encoding

    func testSMCKeyDataStructSizeIsExactly80Bytes() {
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.stride, 80)
        XCTAssertEqual(SMCClient.keyDataStructSize, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_keyInfo_t>.size, 12)
    }

    func testSMCEndianDecoders() throws {
        // BE ui16: 0x0FA0 == 4000 mV
        XCTAssertEqual(try SMCClient.decodeUInt16BE([0x0F, 0xA0]), 4000)
        // BE si16: -256 == 0xFF00
        XCTAssertEqual(try SMCClient.decodeInt16BE([0xFF, 0x00]), -256)
        // BE sp78: 35.5°C -> 35.5 * 256 = 9088 = 0x2380
        XCTAssertEqual(try SMCClient.decodeSP78([0x23, 0x80]), 35.5, accuracy: 0.001)
        // LE IEEE-754 flt: 12.5f -> 0x41480000 -> LE bytes [0x00, 0x00, 0x48, 0x41]
        XCTAssertEqual(try SMCClient.decodeFloatLE([0x00, 0x00, 0x48, 0x41]), 12.5, accuracy: 0.001)
    }

    // MARK: - Charge Limit & Offset

    func testChargeLimitHardwareOffsetMapping() {
        var config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: false
        )

        let decision80 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 60, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(decision80.targetBclm, 77)
        XCTAssertFalse(decision80.targetCh0j)
        XCTAssertEqual(decision80.mode, .charging)

        // 100% UI target always maps to BCLM = 100 (ignores offset)
        config.chargeLimitUI = 100
        let decision100 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 90, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(decision100.targetBclm, 100)
        XCTAssertFalse(decision100.targetCh0j)
        XCTAssertEqual(decision100.mode, .charging)
    }

    func testDisabledRestoresAppleDefault() {
        let config = VoltGuardConfig(enabled: false, chargeLimitUI: 70)
        let decision = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80),
            config: config,
            state: ControllerRuntimeState(sailingHolding: true, heatPaused: true),
            ch0jCapability: .supported
        )
        XCTAssertEqual(decision.targetBclm, 100)
        XCTAssertFalse(decision.targetCh0j)
        XCTAssertEqual(decision.mode, .disabled)
        XCTAssertFalse(decision.preventSleep)
        XCTAssertFalse(decision.updatedState.sailingHolding)
        XCTAssertFalse(decision.updatedState.heatPaused)
    }

    // MARK: - Sailing Mode

    func testSailingModeLatchAndUnlatch() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5 // 75%..80%
        )

        // 1. Below upper limit, not latched -> charge to 80% (BCLM 77)
        let d1 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 78, isCharging: true),
            config: config,
            state: ControllerRuntimeState(sailingHolding: false),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(d1.updatedState.sailingHolding)
        XCTAssertEqual(d1.targetBclm, 77)
        XCTAssertEqual(d1.mode, .charging)

        // 2. Hits 80% -> latches sailing, lowers BCLM to 75 - 3 = 72
        let d2 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80, isCharging: false),
            config: config,
            state: d1.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(d2.updatedState.sailingHolding)
        XCTAssertEqual(d2.targetBclm, 72)
        XCTAssertEqual(d2.mode, .sailing)

        // 3. Drifts to 77% -> stays latched in sailing mode
        let d3 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 77, isCharging: false),
            config: config,
            state: d2.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(d3.updatedState.sailingHolding)
        XCTAssertEqual(d3.targetBclm, 72)
        XCTAssertEqual(d3.mode, .sailing)

        // 4. Drops to 75% -> unlatches sailing, resumes charging toward 80% (BCLM 77)
        let d4 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, isCharging: true),
            config: config,
            state: d3.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(d4.updatedState.sailingHolding)
        XCTAssertEqual(d4.targetBclm, 77)
        XCTAssertEqual(d4.mode, .charging)
    }

    // MARK: - Heat Protection Hysteresis

    func testHeatProtectionHysteresisAndClearsCH0J() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0,
            dischargeTargetUI: 50 // even if discharging with CH0J, heat protection must clear CH0J
        )

        // Trips at >= 40.0°C
        let hot = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 40.5, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertTrue(hot.updatedState.heatPaused)
        XCTAssertEqual(hot.mode, .heatProtected)
        XCTAssertFalse(hot.targetCh0j)
        XCTAssertEqual(hot.targetBclm, 62) // inhibitBclm(70) = 62
        XCTAssertFalse(hot.preventSleep)

        // Stays paused in hysteresis band (38.0°C)
        let warm = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 38.0, externalConnected: true),
            config: config,
            state: hot.updatedState,
            ch0jCapability: .supported
        )
        XCTAssertTrue(warm.updatedState.heatPaused)
        XCTAssertEqual(warm.mode, .heatProtected)
        XCTAssertFalse(warm.targetCh0j)

        // Resumes at <= 36.0°C
        let cool = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 36.0, externalConnected: true),
            config: config,
            state: warm.updatedState,
            ch0jCapability: .supported
        )
        XCTAssertFalse(cool.updatedState.heatPaused)
        XCTAssertEqual(cool.mode, .discharging)
        XCTAssertTrue(cool.targetCh0j)
    }

    // MARK: - Top Up Mode

    func testTopUpModeAndAutoClear() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            topUpActive: true,
            preventSleepDuringActiveOps: true
        )

        // Charging toward 100%
        let charging = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(charging.mode, .topUp)
        XCTAssertEqual(charging.targetBclm, 100)
        XCTAssertFalse(charging.targetCh0j)
        XCTAssertTrue(charging.preventSleep)
        XCTAssertTrue(charging.updatedConfig.topUpActive)

        // Full on AC: still active, preventSleep becomes false
        let fullOnAC = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, isCharging: false, fullyCharged: true),
            config: config,
            state: charging.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(fullOnAC.mode, .topUp)
        XCTAssertEqual(fullOnAC.targetBclm, 100)
        XCTAssertFalse(fullOnAC.preventSleep)
        XCTAssertTrue(fullOnAC.updatedConfig.topUpActive)
        XCTAssertTrue(fullOnAC.statusNote.contains("Top Up complete (100%)"))

        // Unplugged at >= 98%: auto-clears topUpActive and restores normal limit
        let unplugged = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 99, externalConnected: false, isCharging: false),
            config: config,
            state: fullOnAC.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(unplugged.updatedConfig.topUpActive)
        XCTAssertEqual(unplugged.mode, .onBattery)
    }

    // MARK: - Pause Charging Now

    func testPauseChargingNowHoldsOnWallPower() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            pauseChargingActive: true
        )

        let first = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 62, externalConnected: true, isCharging: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(first.mode, .pausedOnAC)
        XCTAssertEqual(first.targetBclm, 54) // 62 - 8
        XCTAssertFalse(first.targetCh0j)
        XCTAssertEqual(first.updatedState.pausedBaselineSoc, 62)

        // Even if reported SoC fluctuates up slightly to 64%, uses min(64, baseline 62) -> 54
        let second = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 64, externalConnected: true, isCharging: false),
            config: config,
            state: first.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(second.mode, .pausedOnAC)
        XCTAssertEqual(second.targetBclm, 54)
        XCTAssertEqual(second.updatedState.pausedBaselineSoc, 62)
    }

    // MARK: - Forced Discharge & Sleep Safety

    func testForcedDischargeCH0JSupportedVsRestrictedVsSleepSafety() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            sailingModeEnabled: false,
            dischargeTargetUI: 50,
            preventSleepDuringActiveOps: true
        )

        // 1. CH0J supported + on AC -> enables CH0J
        let supported = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertEqual(supported.mode, .discharging)
        XCTAssertTrue(supported.targetCh0j)
        XCTAssertEqual(supported.targetBclm, 42) // inhibitBclm(50)
        XCTAssertTrue(supported.preventSleep)

        // 2. CH0J restrictedByOS + on AC -> manual unplug needed, CH0J false
        let restricted = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(restricted.mode, .dischargingManualNeeded)
        XCTAssertFalse(restricted.targetCh0j)
        XCTAssertEqual(restricted.targetBclm, 67) // inhibitBclm(75)
        XCTAssertTrue(restricted.statusNote.contains("unplug charger until 50%"))

        // 3. Sleep safety -> NEVER enable CH0J when sleeping even if supported!
        let sleeping = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertFalse(sleeping.targetCh0j)
        XCTAssertEqual(sleeping.targetBclm, 77)
        XCTAssertFalse(sleeping.preventSleep)

        // 4. Safety floor at 15%: NEVER enable CH0J when SoC <= 15%
        var lowTargetConfig = config
        lowTargetConfig.dischargeTargetUI = 5 // clamped to 15
        let atFloor = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 15, externalConnected: true),
            config: lowTargetConfig,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertFalse(atFloor.targetCh0j)
        XCTAssertNil(atFloor.updatedConfig.dischargeTargetUI)

        // 5. Reaching target clears dischargeTargetUI and holds at limit
        let reached = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 50, externalConnected: true, isCharging: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertNil(reached.updatedConfig.dischargeTargetUI)
        XCTAssertFalse(reached.targetCh0j)
        XCTAssertEqual(reached.targetBclm, 77)
        XCTAssertEqual(reached.mode, .holdingOnAC)
    }

    // MARK: - 6-Step Calibration Mode

    func testCalibrationSixPhaseProgressionAndCompletion() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: false,
            calibration: CalibrationState(
                phase: .chargingTo100,
                phaseStartedAt: t0,
                holdDurationSeconds: 600,
                needsManualUnplug: false
            )
        )
        var state = ControllerRuntimeState()

        // Step 1: chargingTo100 (at 85% -> stays chargingTo100)
        let s1a = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
            config: config,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertEqual(s1a.mode, .calibrating)
        XCTAssertEqual(s1a.targetBclm, 100)
        XCTAssertFalse(s1a.targetCh0j)
        XCTAssertTrue(s1a.preventSleep)
        XCTAssertEqual(s1a.updatedConfig.calibration.phase, .chargingTo100)

        // Reach 100% -> advances to holdingAt100First
        let t1 = t0.addingTimeInterval(300)
        let s1b = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s1a.updatedConfig,
            state: s1a.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t1
        )
        XCTAssertEqual(s1b.updatedConfig.calibration.phase, .holdingAt100First)
        XCTAssertEqual(s1b.targetBclm, 100)
        XCTAssertTrue(s1b.preventSleep)

        // Step 2: holdingAt100First -> after 600s advances to dischargingTo15
        let t2 = t1.addingTimeInterval(600)
        let s2 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s1b.updatedConfig,
            state: s1b.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t2
        )
        XCTAssertEqual(s2.updatedConfig.calibration.phase, .dischargingTo15)
        XCTAssertTrue(s2.updatedConfig.calibration.needsManualUnplug)
        XCTAssertEqual(s2.targetBclm, 10)
        XCTAssertFalse(s2.targetCh0j)

        // Step 3: dischargingTo15 (user unplugs -> needsManualUnplug becomes false)
        let s3a = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 50, externalConnected: false),
            config: s2.updatedConfig,
            state: s2.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t2.addingTimeInterval(60)
        )
        XCTAssertEqual(s3a.updatedConfig.calibration.phase, .dischargingTo15)
        XCTAssertFalse(s3a.updatedConfig.calibration.needsManualUnplug)
        XCTAssertEqual(s3a.targetBclm, 10)

        // Reaches 15% -> advances to holdingAt15
        let t3 = t2.addingTimeInterval(3000)
        let s3b = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 15, externalConnected: true),
            config: s3a.updatedConfig,
            state: s3a.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t3
        )
        XCTAssertEqual(s3b.updatedConfig.calibration.phase, .holdingAt15)
        XCTAssertFalse(s3b.targetCh0j)
        XCTAssertEqual(s3b.targetBclm, 10) // inhibitBclm(15) = max(10, 7) = 10

        // Step 4: holdingAt15 -> after 600s advances to rechargingTo100
        let t4 = t3.addingTimeInterval(600)
        let s4 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 15, externalConnected: true),
            config: s3b.updatedConfig,
            state: s3b.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t4
        )
        XCTAssertEqual(s4.updatedConfig.calibration.phase, .rechargingTo100)
        XCTAssertEqual(s4.targetBclm, 100)
        XCTAssertFalse(s4.targetCh0j)

        // Step 5: rechargingTo100 -> reaches 100%, advances to holdingAt100Final
        let t5 = t4.addingTimeInterval(3600)
        let s5 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s4.updatedConfig,
            state: s4.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t5
        )
        XCTAssertEqual(s5.updatedConfig.calibration.phase, .holdingAt100Final)
        XCTAssertEqual(s5.targetBclm, 100)

        // Step 6: holdingAt100Final -> after 600s completes calibration and restores 80% limit (BCLM 77)
        let t6 = t5.addingTimeInterval(600)
        config = s5.updatedConfig
        state = s5.updatedState
        let s6 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, isCharging: false, fullyCharged: true),
            config: config,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t6
        )
        XCTAssertFalse(s6.updatedConfig.calibration.isActive)
        XCTAssertEqual(s6.updatedConfig.calibration.phase, .idle)
        XCTAssertEqual(s6.targetBclm, 77)
        XCTAssertFalse(s6.targetCh0j)
        XCTAssertEqual(s6.mode, .holdingOnAC)
        XCTAssertFalse(s6.preventSleep)
    }

    // MARK: - Schedules & Per-Minute Deduplication

    func testScheduleTriggeringAndPerMinuteDeduplication() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Monday, Dec 21, 2026 at 08:30:05 UTC (weekday == 2)
        let monday830 = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 21, hour: 8, minute: 30, second: 5
        ))!
        let weekday = calendar.component(.weekday, from: monday830)
        XCTAssertEqual(weekday, 2)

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

        // First evaluation at 08:30:05 triggers topUp
        let first = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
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

        // User cancels topUp within the same minute (08:30:40) -> deduplication prevents re-triggering
        var manuallyCancelledConfig = first.updatedConfig
        manuallyCancelledConfig.topUpActive = false
        let sameMinuteLater = monday830.addingTimeInterval(35)
        let second = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: manuallyCancelledConfig,
            state: first.updatedState,
            ch0jCapability: .restrictedByOS,
            now: sameMinuteLater,
            calendar: calendar
        )
        XCTAssertFalse(second.updatedConfig.topUpActive)
        XCTAssertEqual(second.mode, .charging)
        XCTAssertEqual(second.targetBclm, 77)

        // Next minute (08:31:00) updates key and does not fire 08:30 schedule
        let nextMinute = monday830.addingTimeInterval(60)
        let third = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: manuallyCancelledConfig,
            state: second.updatedState,
            ch0jCapability: .restrictedByOS,
            now: nextMinute,
            calendar: calendar
        )
        XCTAssertFalse(third.updatedConfig.topUpActive)
        XCTAssertEqual(third.updatedState.lastScheduleMinuteKey, "2026-12-21-08-31")
    }

    // MARK: - Live BatteryReader Sanity Check

    func testLiveBatteryReaderSanityCheck() {
        let reader = BatteryReader()
        let smc = try? SMCClient()
        let telemetry = reader.readTelemetry(smc: smc, ch0jCapability: .unknown)

        // Temperature MUST be in realistic Celsius range (10...90°C), never raw deci-Kelvin (300+ K)
        XCTAssertGreaterThanOrEqual(telemetry.temperatureC, 10.0)
        XCTAssertLessThanOrEqual(telemetry.temperatureC, 90.0)
        XCTAssertGreaterThanOrEqual(telemetry.uiSoc, 0)
        XCTAssertLessThanOrEqual(telemetry.uiSoc, 100)
        XCTAssertGreaterThan(telemetry.voltageMv, 0)
        XCTAssertGreaterThan(telemetry.designCapacityMah, 0)
    }
}
