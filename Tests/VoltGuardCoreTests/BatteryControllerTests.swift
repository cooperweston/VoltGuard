import Foundation
import IOKit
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

        let belowLimit = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 39.9),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertEqual(belowLimit.mode, .discharging)
        XCTAssertTrue(belowLimit.targetCh0j)

        // Trips at exactly 40.0°C
        let hot = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 40.0),
            config: config,
            state: belowLimit.updatedState,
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
            sailingModeEnabled: false,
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

        let paused = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 97, externalConnected: false),
            config: config,
            state: charging.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(paused.updatedConfig.topUpActive)
        XCTAssertFalse(paused.preventSleep)

        // At or above 98%, unplugging restores the normal limit.
        for soc in [98, 99] {
            let unplugged = controller.evaluate(
                telemetry: makeTelemetry(uiSoc: soc, externalConnected: false),
                config: config,
                state: fullOnAC.updatedState,
                ch0jCapability: .restrictedByOS
            )
            XCTAssertFalse(unplugged.updatedConfig.topUpActive, "Unplugged at \(soc)%")
            XCTAssertNil(unplugged.updatedState.topUpReachedFullAt)
            XCTAssertEqual(unplugged.targetBclm, 77)
            XCTAssertEqual(unplugged.mode, .onBattery)
        }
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

    func testLiveBatteryReaderSanityCheck() throws {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        try XCTSkipIf(battery == IO_OBJECT_NULL, "No AppleSmartBattery service on this host.")
        defer { IOObjectRelease(battery) }

        let reader = BatteryReader()
        let smc = try? SMCClient()
        let telemetry = reader.readTelemetry(smc: smc, ch0jCapability: .unknown)

        XCTAssertTrue(telemetry.isSampleValid)
        XCTAssertTrue(telemetry.hasSocReading)

        // Temperature MUST be in realistic Celsius range (10...90°C), never raw deci-Kelvin (300+ K)
        XCTAssertGreaterThanOrEqual(telemetry.temperatureC, 10.0)
        XCTAssertLessThanOrEqual(telemetry.temperatureC, 90.0)
        XCTAssertGreaterThanOrEqual(telemetry.uiSoc, 0)
        XCTAssertLessThanOrEqual(telemetry.uiSoc, 100)
        XCTAssertGreaterThan(telemetry.voltageMv, 0)
        XCTAssertGreaterThan(telemetry.designCapacityMah, 0)

        // Verify fast IOKit-only strategy returns consistent SoC, temperature, voltage, and cell data
        let fastTelemetry = reader.readTelemetry(
            smc: nil,
            ch0jCapability: .unknown,
            strategy: .fast(knownBclm: telemetry.smcBclm, knownCh0j: nil, cachedThermistors: telemetry.thermistorTempsC)
        )
        XCTAssertTrue(fastTelemetry.isSampleValid)
        XCTAssertTrue(fastTelemetry.hasSocReading)
        XCTAssertEqual(fastTelemetry.uiSoc, telemetry.uiSoc)
        XCTAssertGreaterThan(fastTelemetry.voltageMv, 0)
        XCTAssertGreaterThanOrEqual(fastTelemetry.temperatureC, 10.0)
        XCTAssertLessThanOrEqual(fastTelemetry.temperatureC, 90.0)
    }

    // MARK: - FastJSON Codec Wire Compatibility

    func testFastJSONCodecMatchesFoundationISO8601() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_797_832_773) // exact whole second for ISO8601 equality
        let schedule = ChargeSchedule(
            id: UUID(),
            name: "Morning \"Top Up\" \\ Test",
            enabled: true,
            weekdays: [2, 3, 4, 5, 6],
            hour: 7,
            minute: 45,
            action: .setLimit,
            limitValue: 85
        )
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5,
            sailingLowerBoundUI: 20,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 41.5,
            heatProtectionResumeTempC: 36.5,
            topUpActive: false,
            pauseChargingActive: false,
            dischargeTargetUI: 45,
            calibration: CalibrationState(
                phase: .holdingAt100First,
                phaseStartedAt: fixedDate,
                holdDurationSeconds: 1800,
                needsManualUnplug: true
            ),
            schedules: [schedule],
            enforceOnSleepWake: true,
            preventSleepDuringActiveOps: true
        )
        let telemetry = BatteryTelemetry(
            timestamp: fixedDate,
            uiSoc: 78,
            rawSoc: 75,
            currentCapacityMah: 5506,
            maxCapacityMah: 7387,
            designCapacityMah: 8790,
            healthPercent: 84.03868,
            cycleCount: 427,
            designCycleCount: 1000,
            voltageMv: 11921,
            amperageMa: -125,
            batteryPowerWatts: -1.49,
            systemPowerWatts: 59.25,
            adapterPowerWatts: 75.875,
            adapterRatedWatts: 94,
            adapterName: "96W USB-C Power Adapter",
            adapterVoltageMv: 20000,
            adapterCurrentMa: 4700,
            cellVoltagesMv: [3973, 3974, 3973],
            cellDeltaMv: 1,
            temperatureC: 38.25,
            thermistorTempsC: ["TB0T": 38.25, "TB1T": 37.125, "TB2T": 38.0],
            externalConnected: true,
            isCharging: false,
            fullyCharged: false,
            timeRemainingMin: 145,
            smcBclm: 77,
            smcCh0j: 0
        )
        let status = DaemonStatus(
            daemonVersion: VoltGuardPaths.version,
            daemonPid: 50103,
            uptimeSeconds: 3286,
            telemetry: telemetry,
            config: config,
            mode: .sailing,
            targetBclm: 72,
            sailingHolding: true,
            heatPaused: false,
            ch0jCapability: .restrictedByOS,
            ch0jActive: false,
            statusNote: "Sailing on wall power (75%–80%, currently 78%)."
        )
        let response = IPCResponse(ok: true, error: nil, status: status, message: "OK\nLine2")

        // 1. VoltGuardCodec encode -> Foundation JSONDecoder(.iso8601) decode
        let fastEncoded = VoltGuardCodec.encodeResponse(response)
        let foundationDecoder = JSONDecoder()
        foundationDecoder.dateDecodingStrategy = .iso8601
        let decodedByFoundation = try foundationDecoder.decode(IPCResponse.self, from: fastEncoded)
        XCTAssertEqual(decodedByFoundation, response)

        // 2. Foundation JSONEncoder(.iso8601) encode -> VoltGuardCodec decode
        let foundationEncoder = JSONEncoder()
        foundationEncoder.dateEncodingStrategy = .iso8601
        let foundationEncoded = try foundationEncoder.encode(response)
        let decodedByFast = try VoltGuardCodec.decodeResponse(from: foundationEncoded)
        XCTAssertEqual(decodedByFast, response)

        // 3. Round-trip every IPCCommand variant across both codecs
        let commands: [IPCCommand] = [
            .getStatus,
            .getMenuBarStatus,
            .updateConfig(config),
            .setChargeLimit(80),
            .setTopUp(true),
            .setTopUp(false),
            .setPauseCharging(true),
            .setPauseCharging(false),
            .startDischarge(40),
            .stopDischarge,
            .startCalibration(holdSeconds: 1800),
            .stopCalibration,
            .resetToDefaults,
            .probeHardware,
            .patchConfig(ConfigPatch(expectedRevision: 4, enabled: true, chargeLimitUI: 75, sailingModeEnabled: true, sailingDifference: 8, sailingLowerBoundUI: 25, topUpAutoRevertMinutes: 60)),
            .upsertSchedule(schedule),
            .toggleSchedule(id: schedule.id, enabled: false),
            .deleteSchedule(id: schedule.id),
        ]
        for cmd in commands {
            let line = VoltGuardCodec.encodeCommandLine(cmd)
            let trimmed = line.dropLast() // strip '\n'
            let parsedFast = try VoltGuardCodec.decodeCommand(from: Data(trimmed))
            XCTAssertEqual(parsedFast, cmd)
            let parsedFoundation = try foundationDecoder.decode(IPCCommand.self, from: Data(trimmed))
            XCTAssertEqual(parsedFoundation, cmd)

            let fEnc = try foundationEncoder.encode(cmd)
            let parsedFromFoundation = try VoltGuardCodec.decodeCommand(from: fEnc)
            XCTAssertEqual(parsedFromFoundation, cmd)
        }
    }

    // MARK: - P0 Safety, Validity, Sleep & Schedule Catch-Up Regressions

    func testInvalidBatterySampleGuardDoesNotAdvanceDischargeOrCalibration() {
        let invalidTelemetry = BatteryTelemetry(
            isSampleValid: false,
            hasSocReading: false,
            uiSoc: 0,
            externalConnected: false
        )

        // Forced discharge at target 40% must NOT complete on an invalid 0% sample
        let dischargeCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, dischargeTargetUI: 40)
        let d1 = controller.evaluate(
            telemetry: invalidTelemetry,
            config: dischargeCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(d1.updatedConfig.dischargeTargetUI, 40)
        XCTAssertFalse(d1.targetCh0j)
        XCTAssertFalse(d1.preventSleep)

        // Calibration dischargingTo15 must NOT advance to holdingAt15 on an invalid 0% sample
        let calCfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            calibration: CalibrationState(phase: .dischargingTo15, phaseStartedAt: Date(), holdDurationSeconds: 600)
        )
        let d2 = controller.evaluate(
            telemetry: invalidTelemetry,
            config: calCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(d2.updatedConfig.calibration.phase, .dischargingTo15)
        XCTAssertFalse(d2.targetCh0j)
    }

    func testCalibrationCutoffRequiresValidSampleAndExternalPower() {
        let config = VoltGuardConfig(calibration: CalibrationState(phase: .dischargingTo15))
        let sample = makeTelemetry(uiSoc: 50)
        func evaluate(_ telemetry: BatteryTelemetry) -> ControllerDecision {
            controller.evaluate(
                telemetry: telemetry,
                config: config,
                state: ControllerRuntimeState(),
                ch0jCapability: .supported
            )
        }

        let active = evaluate(sample)
        XCTAssertTrue(active.targetCh0j)
        XCTAssertTrue(active.preventSleep)
        XCTAssertFalse(active.updatedConfig.calibration.needsManualUnplug)

        var invalid = sample
        invalid.isSampleValid = false
        var missingSoc = sample
        missingSoc.hasSocReading = false
        for telemetry in [invalid, missingSoc] {
            let held = evaluate(telemetry)
            XCTAssertEqual(held.updatedConfig.calibration.phase, .dischargingTo15)
            XCTAssertFalse(held.targetCh0j)
            XCTAssertFalse(held.preventSleep)
        }

        XCTAssertFalse(evaluate(makeTelemetry(uiSoc: 50, externalConnected: false)).targetCh0j)
        let atFloor = evaluate(makeTelemetry(uiSoc: 15))
        XCTAssertFalse(atFloor.targetCh0j)
        XCTAssertEqual(atFloor.updatedConfig.calibration.phase, .holdingAt15)
    }

    func testCalibrationUnpluggedNeedsManualPlugInAndEmergencyAbort() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            calibration: CalibrationState(
                phase: .holdingAt15,
                phaseStartedAt: t0,
                holdDurationSeconds: 600
            ),
            preventSleepDuringActiveOps: true
        )

        // Just above the emergency threshold, wait for power even after the hold time.
        let unplugged = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 9, externalConnected: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(900)
        )
        XCTAssertEqual(unplugged.updatedConfig.calibration.phase, .holdingAt15)
        XCTAssertTrue(unplugged.updatedConfig.calibration.needsManualPlugIn)
        XCTAssertFalse(unplugged.preventSleep)

        // Emergency low-battery abort at <= 8% unplugged -> cancels calibration cleanly
        let abortTime = t0.addingTimeInterval(1200)
        for soc in [8, 7] {
            let critical = controller.evaluate(
                telemetry: makeTelemetry(uiSoc: soc, externalConnected: false),
                config: unplugged.updatedConfig,
                state: unplugged.updatedState,
                ch0jCapability: .restrictedByOS,
                now: abortTime
            )
            XCTAssertEqual(critical.updatedConfig.calibration.phase, .idle, "Unplugged at \(soc)%")
            XCTAssertEqual(critical.updatedState.lastCalibrationOutcome, .emergencyAborted)
            XCTAssertEqual(critical.updatedState.lastCalibrationEndedAt, abortTime)
            XCTAssertFalse(critical.targetCh0j)
            XCTAssertFalse(critical.preventSleep)
        }

        // Respects preventSleepDuringActiveOps = false during calibration
        var allowSleepCfg = config
        allowSleepCfg.preventSleepDuringActiveOps = false
        let onAC = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 15, externalConnected: true),
            config: allowSleepCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(100)
        )
        XCTAssertFalse(onAC.preventSleep)
    }

    func testSleepPreservesHeatAndPauseChargeInhibition() {
        // Paused at 50% with 80% configured limit -> sleep must keep inhibitBclm(50) = 42, not relax to 77
        let pausedCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, pauseChargingActive: true)
        let pausedSleep = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 50, externalConnected: true),
            config: pausedCfg,
            state: ControllerRuntimeState(pausedBaselineSoc: 50),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertEqual(pausedSleep.targetBclm, 42)
        XCTAssertFalse(pausedSleep.targetCh0j)
        XCTAssertFalse(pausedSleep.preventSleep)

        // Heat protected during Top Up -> sleep must keep inhibitBclm(70) = 62, not relax to 100
        let hotTopUpCfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0,
            topUpActive: true
        )
        let hotSleep = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 42.0, externalConnected: true),
            config: hotTopUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertEqual(hotSleep.targetBclm, 62)
        XCTAssertTrue(hotSleep.updatedState.heatPaused)
        XCTAssertFalse(hotSleep.targetCh0j)
    }

    func testTopUpAutoRevertsOnACAndReleasesSleepWhenUnplugged() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            sailingModeEnabled: false,
            topUpActive: true,
            topUpAutoRevertMinutes: 60,
            preventSleepDuringActiveOps: true
        )

        // Unplugged at 70% while Top Up is armed -> must NOT prevent sleep
        let unplugged = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, externalConnected: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertEqual(unplugged.mode, .topUp)
        XCTAssertFalse(unplugged.preventSleep)

        // Reaches 100% on AC -> stamps topUpReachedFullAt
        let full = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertTrue(full.updatedConfig.topUpActive)
        XCTAssertEqual(full.updatedState.topUpReachedFullAt, t0)

        // 60 minutes later on AC -> auto-reverts topUpActive and restores 80% limit (BCLM 77)
        let reverted = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: full.updatedConfig,
            state: full.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(3600)
        )
        XCTAssertFalse(reverted.updatedConfig.topUpActive)
        XCTAssertEqual(reverted.targetBclm, 77)
        XCTAssertEqual(reverted.mode, .holdingOnAC)
    }

    func testScheduleWakeCatchUpAndCalibrationSafety() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Monday Dec 21, 2026: last evaluated at 07:50, wakes up at 08:30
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
            telemetry: makeTelemetry(uiSoc: 70, externalConnected: true, isCharging: true),
            config: cfg,
            state: prevState,
            ch0jCapability: .restrictedByOS,
            now: afterWake,
            calendar: calendar
        )
        // Caught up the missed 08:00 setLimit -> 75%, did NOT retroactively start calibration after sleep!
        XCTAssertEqual(decision.updatedConfig.chargeLimitUI, 75)
        XCTAssertFalse(decision.updatedConfig.calibration.isActive)
        XCTAssertEqual(decision.updatedState.lastFiredScheduleOccurrences[limitSchedule.id.uuidString], "2026-12-21-08-00")
    }

    func testCentralizedLimitsAndSailingLowerBound() {
        let cfg = VoltGuardConfig(chargeLimitUI: 25, sailingDifference: 15)
        XCTAssertEqual(cfg.sailingLowerBound(), 20) // clamped at canonical sailingMinLowerBound = 20
        XCTAssertEqual(VoltGuardConfig.Limits.chargeLimitRange, 20...100)
        XCTAssertEqual(VoltGuardConfig.Limits.sailingDifferenceRange, 5...80)
        XCTAssertEqual(VoltGuardConfig.Limits.sailingDifferenceStep, 5)

        // 80% limit can step in 5% increments all the way down to 20% (width 60%) with no dead steps past 20%
        let cfg80 = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 60)
        XCTAssertEqual(cfg80.sailingLowerBound(), 20)
        XCTAssertEqual(cfg80.maxSteppedSailingDifference(), 60)
        XCTAssertNil(cfg80.nextSailingDifference(increment: true))
        XCTAssertEqual(cfg80.nextSailingDifference(increment: false), 55)

        // 95% and 99% limits can also reach 20% in 5% increments
        let cfg95 = VoltGuardConfig(chargeLimitUI: 95, sailingDifference: 75)
        XCTAssertEqual(cfg95.sailingLowerBound(), 20)
        XCTAssertEqual(cfg95.maxSteppedSailingDifference(), 75)
        XCTAssertNil(cfg95.nextSailingDifference(increment: true))

        let cfg99 = VoltGuardConfig(chargeLimitUI: 99, sailingDifference: 75)
        XCTAssertEqual(cfg99.maxSteppedSailingDifference(), 80)
        XCTAssertEqual(cfg99.nextSailingDifference(increment: true), 80)
        XCTAssertEqual(VoltGuardConfig(chargeLimitUI: 99, sailingDifference: 80).sailingLowerBound(), 20)

        // Non-multiple-of-5 CLI values snap cleanly to 5% increments
        let cfgOdd = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 8)
        XCTAssertEqual(cfgOdd.nextSailingDifference(increment: true), 10)
        XCTAssertEqual(cfgOdd.nextSailingDifference(increment: false), 5)

        // Minimum bound (5%) stops decrementing cleanly
        let cfgMin = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 5)
        XCTAssertNil(cfgMin.nextSailingDifference(increment: false))
        XCTAssertEqual(cfgMin.nextSailingDifference(increment: true), 10)

        // Sailing mode controller at 80% limit with 60% width holds BCLM at 20 - 3 = 17
        let holdingAt20 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80, isCharging: false),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80, hardwareOffset: 3, sailingModeEnabled: true, sailingDifference: 60),
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(holdingAt20.updatedState.sailingHolding)
        XCTAssertEqual(holdingAt20.targetBclm, 17)
        XCTAssertEqual(holdingAt20.mode, .sailing)
    }

    func testSailingResumeThresholdSteppingAndLimitChanges() {
        XCTAssertEqual(VoltGuardConfig.Limits.sailingLowerBoundRange, 20...95)

        // Explicit resume-at threshold stays fixed when charge limit is raised (80% -> 90%)
        let cfgExplicit20 = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 60, sailingLowerBoundUI: 20)
        XCTAssertEqual(cfgExplicit20.sailingLowerBound(), 20)
        XCTAssertEqual(cfgExplicit20.sailingLowerBound(for: 90), 20)
        XCTAssertEqual(cfgExplicit20.maxSailingLowerBound(), 75)
        XCTAssertNil(cfgExplicit20.nextSailingLowerBound(increment: false))
        XCTAssertEqual(cfgExplicit20.nextSailingLowerBound(increment: true), 25)

        // Upper cap at chargeLimitUI - 5 (75% for 80% limit), dynamically capped when limit drops
        let cfgExplicit75 = VoltGuardConfig(chargeLimitUI: 80, sailingLowerBoundUI: 75)
        XCTAssertEqual(cfgExplicit75.sailingLowerBound(), 75)
        XCTAssertNil(cfgExplicit75.nextSailingLowerBound(increment: true))
        XCTAssertEqual(cfgExplicit75.nextSailingLowerBound(increment: false), 70)
        XCTAssertEqual(cfgExplicit75.sailingLowerBound(for: 60), 55)
        XCTAssertEqual(cfgExplicit75.nextSailingLowerBound(increment: false, for: 60), 50)
        XCTAssertNil(cfgExplicit75.nextSailingLowerBound(increment: true, for: 60))

        // Non-multiple-of-5 limits (83%, 99%) step cleanly to 5% increments and reach limit - 5
        let cfg83Top = VoltGuardConfig(chargeLimitUI: 83, sailingLowerBoundUI: 78)
        XCTAssertEqual(cfg83Top.maxSailingLowerBound(), 78)
        XCTAssertNil(cfg83Top.nextSailingLowerBound(increment: true))
        XCTAssertEqual(cfg83Top.nextSailingLowerBound(increment: false), 75)

        let cfg83At75 = VoltGuardConfig(chargeLimitUI: 83, sailingLowerBoundUI: 75)
        XCTAssertEqual(cfg83At75.nextSailingLowerBound(increment: true), 78)
        XCTAssertEqual(cfg83At75.nextSailingLowerBound(increment: false), 70)

        let cfgOdd = VoltGuardConfig(chargeLimitUI: 80, sailingLowerBoundUI: 43)
        XCTAssertEqual(cfgOdd.nextSailingLowerBound(increment: true), 45)
        XCTAssertEqual(cfgOdd.nextSailingLowerBound(increment: false), 40)

        // At 20% and 25% limits, lower bound is 20% with no further steps
        let cfg25 = VoltGuardConfig(chargeLimitUI: 25, sailingLowerBoundUI: 20)
        XCTAssertEqual(cfg25.sailingLowerBound(), 20)
        XCTAssertNil(cfg25.nextSailingLowerBound(increment: true))
        XCTAssertNil(cfg25.nextSailingLowerBound(increment: false))

        // At 20% limit (lower == upper), sailing does not enter degenerate 20%–20% holding mode
        let at20 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 20, isCharging: false),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 20, hardwareOffset: 3, sailingModeEnabled: true, sailingLowerBoundUI: 20),
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(at20.updatedState.sailingHolding)
        XCTAssertEqual(at20.targetBclm, 17)
        XCTAssertEqual(at20.mode, .holdingOnAC)

        // Controller honors explicit sailingLowerBoundUI = 20 even when sailingDifference is 5
        let holdingExplicit = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80, isCharging: false),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80, hardwareOffset: 3, sailingModeEnabled: true, sailingDifference: 5, sailingLowerBoundUI: 20),
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(holdingExplicit.updatedState.sailingHolding)
        XCTAssertEqual(holdingExplicit.targetBclm, 17)
        XCTAssertEqual(holdingExplicit.mode, .sailing)
    }

    func testInvalidTelemetryPreservesHeatAndPauseInhibition() {
        let hotTopUpCfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0,
            topUpActive: true
        )
        // Step 1: Trigger heat protection at 45% SoC -> inhibitory BCLM = 37
        let hotDecision = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 45, temperatureC: 42.0, externalConnected: true),
            config: hotTopUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(hotDecision.updatedState.heatPaused)
        XCTAssertEqual(hotDecision.targetBclm, 37)

        // Step 2: Next sample is invalid (missing IOKit sample) -> MUST preserve 37, never relax to 100% Top Up
        let invalidSample = BatteryTelemetry(isSampleValid: false, hasSocReading: false, uiSoc: 0, externalConnected: true)
        let duringInvalid = controller.evaluate(
            telemetry: invalidSample,
            config: hotDecision.updatedConfig,
            state: hotDecision.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(duringInvalid.targetBclm, 37)
        XCTAssertEqual(duringInvalid.mode, .heatProtected)
        XCTAssertTrue(duringInvalid.updatedState.heatPaused)

        // Step 3: Valid SoC but missing temperature (0.0°C, hasTemperatureReading = false) -> MUST NOT clear heatPaused
        let missingTemp = BatteryTelemetry(
            isSampleValid: true,
            hasSocReading: true,
            uiSoc: 45,
            temperatureC: 0.0,
            hasTemperatureReading: false,
            externalConnected: true
        )
        let duringMissingTemp = controller.evaluate(
            telemetry: missingTemp,
            config: hotDecision.updatedConfig,
            state: hotDecision.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(duringMissingTemp.updatedState.heatPaused)
        XCTAssertEqual(duringMissingTemp.targetBclm, 37)

        // Step 4: Manual pause during invalid sample also preserves inhibitory BCLM
        let pauseCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, pauseChargingActive: true)
        let paused = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 50, externalConnected: true),
            config: pauseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(paused.targetBclm, 42)
        let pausedInvalid = controller.evaluate(
            telemetry: invalidSample,
            config: paused.updatedConfig,
            state: paused.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(pausedInvalid.targetBclm, 42)
        XCTAssertEqual(pausedInvalid.mode, .pausedOnAC)
    }

    func testSleepDuringCalibrationLowPhasePreservesInhibition() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        for phase in [CalibrationPhase.dischargingTo15, CalibrationPhase.holdingAt15] {
            let cfg = VoltGuardConfig(
                enabled: true,
                chargeLimitUI: 80,
                calibration: CalibrationState(phase: phase, phaseStartedAt: t0, holdDurationSeconds: 1800)
            )
            let decision = controller.evaluate(
                telemetry: makeTelemetry(uiSoc: 15, externalConnected: true),
                config: cfg,
                state: ControllerRuntimeState(),
                ch0jCapability: .supported,
                isSleeping: true,
                now: t0
            )
            XCTAssertEqual(decision.targetBclm, 10, "Phase \(phase) must inhibit charging during sleep")
            XCTAssertFalse(decision.targetCh0j)
            XCTAssertFalse(decision.preventSleep)
        }
    }

    func testCalibrationHoldPausesWhileDisconnectedAndRecordsOutcome() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            calibration: CalibrationState(
                phase: .holdingAt100Final,
                phaseStartedAt: t0,
                holdDurationSeconds: 600,
                holdAccumulatedSeconds: 0,
                lastHoldTickAt: t0
            )
        )
        var state = ControllerRuntimeState()

        // Connected at 100% for 200s -> accumulates 200s
        let d1 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(200)
        )
        cfg = d1.updatedConfig
        state = d1.updatedState
        XCTAssertEqual(cfg.calibration.phase, .holdingAt100Final)
        XCTAssertEqual(cfg.calibration.holdAccumulatedSeconds, 200, accuracy: 0.5)

        // Unplugged for 1000s (well past 600s wall time!) -> must NOT advance or complete!
        let d2 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 92, externalConnected: false),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(1200)
        )
        cfg = d2.updatedConfig
        state = d2.updatedState
        XCTAssertEqual(cfg.calibration.phase, .holdingAt100Final)
        XCTAssertNil(cfg.calibration.lastHoldTickAt)
        XCTAssertEqual(cfg.calibration.holdAccumulatedSeconds, 200, accuracy: 0.5)

        // Reconnect at 100% -> resumes timer without counting disconnected time
        let d3 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(1300)
        )
        cfg = d3.updatedConfig
        state = d3.updatedState
        XCTAssertEqual(cfg.calibration.phase, .holdingAt100Final)
        XCTAssertEqual(cfg.calibration.holdAccumulatedSeconds, 200, accuracy: 0.5)
        XCTAssertEqual(cfg.calibration.lastHoldTickAt, t0.addingTimeInterval(1300))

        // 400s more connected at 100% -> total 600s -> completes cleanly and stamps .completed outcome
        let d4 = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(1700)
        )
        XCTAssertFalse(d4.updatedConfig.calibration.isActive)
        XCTAssertEqual(d4.updatedState.lastCalibrationOutcome, .completed)
        XCTAssertNotNil(d4.updatedState.lastCalibrationEndedAt)
    }

    func testScheduleCatchUpHandles62SecondGapAndNewlyEnabledSchedules() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // 62-second sleep skipping the entire 08:00 minute: 07:59:59 -> 08:01:01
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
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: cfg,
            state: prevState,
            ch0jCapability: .restrictedByOS,
            now: tAfter,
            calendar: calendar
        )
        XCTAssertEqual(caughtUp.updatedConfig.chargeLimitUI, 70)

        // While all schedules are disabled, lastScheduleEvaluationAt MUST stay fresh so enabling a schedule at 10:00
        // does not retroactively fire an 08:00 schedule.
        let tDisabledTick = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 59, second: 50))!
        let tEnableTick = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 0, second: 0))!
        var disabledSched = sched
        disabledSched.enabled = false
        let disabledCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [disabledSched])
        let tickWhileDisabled = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: disabledCfg,
            state: ControllerRuntimeState(lastScheduleEvaluationAt: tBefore),
            ch0jCapability: .restrictedByOS,
            now: tDisabledTick,
            calendar: calendar
        )
        XCTAssertEqual(tickWhileDisabled.updatedState.lastScheduleEvaluationAt, tDisabledTick)

        let enabledCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [sched])
        let afterEnable = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: enabledCfg,
            state: tickWhileDisabled.updatedState,
            ch0jCapability: .restrictedByOS,
            now: tEnableTick,
            calendar: calendar
        )
        XCTAssertEqual(afterEnable.updatedConfig.chargeLimitUI, 80, "Newly enabled schedule must not fire retroactively")
    }

    func testFastJSONRejectsTrailingDataAndRoundTripsExtendedStatus() throws {
        // Concatenated frames in a single buffer MUST fail decoding instead of silently dropping the second command
        let concatenated = Data("{\"getStatus\":{}}{\"stopDischarge\":{}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeCommand(from: concatenated))

        // New lightweight power command round-trip
        let powerCmdData = VoltGuardCodec.encodeCommandLine(.getMenuBarPowerStatus)
        let decodedPowerCmd = try VoltGuardCodec.decodeCommand(from: powerCmdData)
        XCTAssertEqual(decodedPowerCmd, .getMenuBarPowerStatus)

        // Extended DaemonStatus + BatteryTelemetry + CalibrationState round-trip
        let endedAt = Date(timeIntervalSince1970: 1_700_005_000)
        let lastTick = Date(timeIntervalSince1970: 1_700_004_900)
        let status = DaemonStatus(
            configRevision: 42,
            telemetry: BatteryTelemetry(
                timestamp: endedAt,
                isSampleValid: true,
                hasSocReading: true,
                uiSoc: 78,
                rawSoc: 75,
                temperatureC: 33.4,
                hasTemperatureReading: true,
                smcBclm: 77,
                smcCh0j: 0,
                smcBclmFresh: true,
                smcCh0jFresh: true
            ),
            config: VoltGuardConfig(
                calibration: CalibrationState(
                    phase: .holdingAt100First,
                    phaseStartedAt: lastTick,
                    holdDurationSeconds: 1800,
                    holdAccumulatedSeconds: 425.5,
                    lastHoldTickAt: lastTick
                )
            ),
            lastCalibrationOutcome: .completed,
            lastCalibrationEndedAt: endedAt,
            lastFiredScheduleOccurrences: ["sched-1": "2026-12-21-08-00"]
        )
        let resp = IPCResponse(ok: true, status: status, message: "OK")
        let encoded = VoltGuardCodec.encodeResponse(resp, appendNewline: false)
        let decoded = try VoltGuardCodec.decodeResponse(from: encoded)
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.status?.configRevision, 42)
        XCTAssertEqual(decoded.status?.telemetry.hasTemperatureReading, true)
        XCTAssertEqual(decoded.status?.telemetry.smcBclmFresh, true)
        XCTAssertEqual(decoded.status?.telemetry.smcCh0jFresh, true)
        XCTAssertEqual(decoded.status?.config.calibration.holdAccumulatedSeconds ?? -1, 425.5, accuracy: 0.01)
        XCTAssertEqual(decoded.status?.config.calibration.lastHoldTickAt, lastTick)
        XCTAssertEqual(decoded.status?.lastCalibrationOutcome, .completed)
        XCTAssertEqual(decoded.status?.lastCalibrationEndedAt, endedAt)
        XCTAssertEqual(decoded.status?.lastFiredScheduleOccurrences["sched-1"], "2026-12-21-08-00")
        _ = status.daemonVersion
    }

    func testScheduleRaisingLimitExitsSailingHold() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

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

        // Start in active sailing hold at 79% with 80% limit and 30% sailing window (lower = 50%)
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
            telemetry: makeTelemetry(uiSoc: 79, externalConnected: true, isCharging: true),
            config: config,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: raiseTime,
            calendar: calendar
        )

        XCTAssertEqual(decision.updatedConfig.chargeLimitUI, 90)
        XCTAssertFalse(decision.updatedState.sailingHolding, "Raising limit via schedule must clear sailing hold so charging resumes")
        XCTAssertEqual(decision.targetBclm, 87, "Target BCLM should be 90 - 3 = 87, not sailing lower bound 57")
        XCTAssertEqual(decision.mode, .charging)
    }

    func testFastJSONGuardsOverflowPidAndDerivedFieldsAndRequiredScheduleKeys() throws {
        // 1. Overflowing Int32 daemonPid must throw (not trap with SIGILL)
        let overflowPidJSON = Data("{\"ok\":true,\"status\":{\"daemonPid\":999999999999}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: overflowPidJSON))

        // 2. Omitted hasTemperatureReading derives from temperatureC > 0 (matching Codable init)
        let legacyTelemetryJSON = Data("{\"ok\":true,\"status\":{\"telemetry\":{\"temperatureC\":34.5}}}".utf8)
        let decodedLegacy = try VoltGuardCodec.decodeResponse(from: legacyTelemetryJSON)
        XCTAssertEqual(decodedLegacy.status?.telemetry.hasTemperatureReading, true)
        XCTAssertEqual(decodedLegacy.status?.telemetry.temperatureC ?? 0, 34.5, accuracy: 0.01)

        // 3. ChargeSchedule missing required fields must throw rather than fabricating defaults
        let incompleteScheduleJSON = Data("{\"ok\":true,\"status\":{\"config\":{\"schedules\":[{\"name\":\"Broken\"}]}}}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: incompleteScheduleJSON))
    }

    func testSleepAndInvalidTelemetryPreserveSailingHoldLowerBound() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingLowerBoundUI: 60
        )
        let holdingState = ControllerRuntimeState(sailingHolding: true)

        // While sleeping inside the sailing window (72% between 60% and 80%), keep BCLM at lower bound (60 - 3 = 57)
        let sleepDecision = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 72, externalConnected: true, isCharging: false),
            config: cfg,
            state: holdingState,
            ch0jCapability: .restrictedByOS,
            isSleeping: true
        )
        XCTAssertEqual(sleepDecision.targetBclm, 57)
        XCTAssertFalse(sleepDecision.targetCh0j)
        XCTAssertEqual(sleepDecision.mode, .sailing)

        // During a transient invalid battery sample, also preserve the sailing lower bound
        var invalidTelemetry = makeTelemetry(uiSoc: 0, externalConnected: true, isCharging: false)
        invalidTelemetry.isSampleValid = false
        invalidTelemetry.hasSocReading = false
        let invalidDecision = controller.evaluate(
            telemetry: invalidTelemetry,
            config: cfg,
            state: holdingState,
            ch0jCapability: .restrictedByOS,
            isSleeping: false
        )
        XCTAssertEqual(invalidDecision.targetBclm, 57)
        XCTAssertFalse(invalidDecision.targetCh0j)
        XCTAssertEqual(invalidDecision.mode, .sailing)
    }

    func testSharedMemoryRejectsExpiredStatusAndStaleSMCIndependently() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("voltguard-age-\(UUID().uuidString).shm").path
        let writer = try XCTUnwrap(SharedMemoryWriter(path: path))
        defer { writer.close(unlinkFile: true) }
        let reader = SharedMemoryReader(path: path)
        defer { reader.close() }

        let status = DaemonStatus(daemonPid: getpid())
        let json = VoltGuardCodec.encodeStatus(status)
        func publish(updatedAt: UInt64, lastFullSMC: UInt64) {
            writer.publish(
                status: status, encodedStatusJSON: json, startedAtUptimeNs: 1,
                updatedAtUptimeNs: updatedAt, lastFullSMCUptimeNs: lastFullSMC,
                lastPowerUptimeNs: updatedAt
            )
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let ttl: UInt64 = 5_000_000_000
        publish(updatedAt: 1, lastFullSMC: 1)
        XCTAssertNotNil(reader.readStatus())
        XCTAssertNil(reader.readStatus(maxAgeNs: ttl))

        publish(updatedAt: now, lastFullSMC: 1)
        XCTAssertNotNil(reader.readStatus(maxAgeNs: ttl))
        XCTAssertNil(reader.readStatus(maxAgeNs: ttl, requireFreshFullSMC: true, fullSMCTTLNs: ttl))

        publish(updatedAt: now, lastFullSMC: now)
        XCTAssertNotNil(reader.readStatus(maxAgeNs: ttl, requireFreshFullSMC: true, fullSMCTTLNs: ttl))
    }

    func testSharedMemorySeqLockRoundTripAndConcurrentReads() throws {
        let shmPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("voltguard-test-\(UUID().uuidString).shm").path
        defer { _ = unlink(shmPath) }

        guard let writer = SharedMemoryWriter(path: shmPath) else {
            XCTFail("Failed to create SharedMemoryWriter at \(shmPath)")
            return
        }
        let reader = SharedMemoryReader(path: shmPath)
        defer {
            reader.close()
            writer.close(unlinkFile: true)
        }

        let nowNs = DispatchTime.now().uptimeNanoseconds
        let fixedDate = Date(timeIntervalSince1970: 1_797_832_773)
        let status = DaemonStatus(
            daemonPid: getpid(),
            uptimeSeconds: 123,
            configRevision: 7,
            telemetry: BatteryTelemetry(
                timestamp: fixedDate,
                uiSoc: 78,
                rawSoc: 75,
                batteryPowerWatts: -1.5,
                systemPowerWatts: 22.4,
                adapterPowerWatts: 25.0,
                temperatureC: 34.5,
                externalConnected: true,
                smcBclm: 77
            ),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80),
            mode: .sailing,
            targetBclm: 72,
            sailingHolding: true,
            heatPaused: false,
            ch0jCapability: .restrictedByOS,
            statusNote: "Sailing test"
        )
        let encoded = VoltGuardCodec.encodeStatus(status)
        writer.publish(
            status: status,
            encodedStatusJSON: encoded,
            startedAtUptimeNs: nowNs &- 123_000_000_000,
            updatedAtUptimeNs: nowNs,
            lastFullSMCUptimeNs: nowNs,
            lastPowerUptimeNs: nowNs
        )

        // 1. Fast POD snapshot (~50 ns, zero JSON)
        let fast = try XCTUnwrap(reader.readFastSnapshot())
        XCTAssertEqual(fast.daemonPid, getpid())
        XCTAssertEqual(fast.configRevision, 7)
        XCTAssertEqual(fast.uiSoc, 78)
        XCTAssertEqual(fast.rawSoc, 75)
        XCTAssertEqual(fast.chargeLimitUI, 80)
        XCTAssertEqual(fast.targetBclm, 72)
        XCTAssertEqual(fast.smcBclm, 77)
        XCTAssertEqual(fast.mode, .sailing)
        XCTAssertEqual(fast.ch0jCapability, .restrictedByOS)
        XCTAssertTrue(fast.sailingHolding)
        XCTAssertFalse(fast.heatPaused)
        XCTAssertEqual(fast.systemPowerWatts, 22.4, accuracy: 0.001)
        XCTAssertEqual(fast.temperatureC, 34.5, accuracy: 0.001)

        // 2. Full DaemonStatus decode from mmap JSON
        let (_, decodedStatus) = try XCTUnwrap(reader.readStatus(maxAgeNs: 5_000_000_000, requireFreshFullSMC: true))
        XCTAssertEqual(decodedStatus.configRevision, 7)
        XCTAssertEqual(decodedStatus.telemetry.uiSoc, 78)
        XCTAssertEqual(decodedStatus.mode, .sailing)
        XCTAssertEqual(decodedStatus.statusNote, "Sailing test")

        // 3. Concurrent writer + reader tear-free stress test
        let writeGroup = DispatchGroup()
        let firstPublished = DispatchSemaphore(value: 0)
        writeGroup.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            defer { writeGroup.leave() }
            for i in 1...500 {
                var s = status
                s.configRevision = UInt64(i)
                s.telemetry.uiSoc = i % 101
                s.targetBclm = (i % 80) + 10
                let json = VoltGuardCodec.encodeStatus(s)
                let t = DispatchTime.now().uptimeNanoseconds
                writer.publish(
                    status: s,
                    encodedStatusJSON: json,
                    startedAtUptimeNs: t,
                    updatedAtUptimeNs: t,
                    lastFullSMCUptimeNs: t,
                    lastPowerUptimeNs: t
                )
                if i == 1 { firstPublished.signal() }
            }
        }
        firstPublished.wait()
        var successfulReads = 0
        for _ in 0..<500 {
            if let (snap, st) = reader.readStatus(maxAgeNs: 5_000_000_000) {
                successfulReads += 1
                XCTAssertEqual(snap.configRevision, st.configRevision)
                XCTAssertEqual(snap.uiSoc, st.telemetry.uiSoc)
                XCTAssertEqual(snap.targetBclm, st.targetBclm)
            }
        }
        writeGroup.wait()
        XCTAssertGreaterThan(successfulReads, 0, "No snapshots were checked for consistency")
        let final = try XCTUnwrap(reader.readStatus(maxAgeNs: 5_000_000_000))
        XCTAssertEqual(final.snapshot.configRevision, 500)
        XCTAssertEqual(final.status.configRevision, 500)

        // 4. Clean shutdown sets daemonPid = 0 & jsonLength = 0 and unlinks the old inode
        writer.close(unlinkFile: true)
        XCTAssertNil(reader.readFastSnapshot())
        XCTAssertNil(reader.readStatus(maxAgeNs: 5_000_000_000))

        // 5. Daemon restart onto a new inode must automatically remap in existing readers
        guard let restartedWriter = SharedMemoryWriter(path: shmPath) else {
            XCTFail("Failed to recreate SharedMemoryWriter at \(shmPath)")
            return
        }
        defer { restartedWriter.close(unlinkFile: true) }
        var restartedStatus = status
        restartedStatus.configRevision = 999
        let restartedNowNs = DispatchTime.now().uptimeNanoseconds
        restartedWriter.publish(
            status: restartedStatus,
            encodedStatusJSON: VoltGuardCodec.encodeStatus(restartedStatus),
            startedAtUptimeNs: restartedNowNs,
            updatedAtUptimeNs: restartedNowNs,
            lastFullSMCUptimeNs: restartedNowNs,
            lastPowerUptimeNs: restartedNowNs
        )
        let (_, remappedStatus) = try XCTUnwrap(reader.readStatus(maxAgeNs: 5_000_000_000))
        XCTAssertEqual(remappedStatus.configRevision, 999)
    }

    func testPowerCyclesSavedAccumulationAndFastJSONRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_797_832_000)
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5
        )

        // Initial sample at 80% on wall power establishes baseline
        var tel = BatteryTelemetry(
            uiSoc: 80,
            rawSoc: 77,
            currentCapacityMah: 6000,
            maxCapacityMah: 7500,
            designCapacityMah: 8790,
            temperatureC: 32.0,
            externalConnected: true,
            isCharging: false
        )
        let d0 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertEqual(d0.updatedState.savingsTrackingSince, t0)
        XCTAssertEqual(d0.updatedState.estimatedCyclesSaved, 0.0, accuracy: 0.0001)

        // Hold 10 hours on wall power at 80% in sailing hold -> accumulates ~0.20 cycles saved (0.018 + 0.002)/hr
        let t1 = t0.addingTimeInterval(10 * 3600)
        let d1 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: d0.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t1
        )
        XCTAssertEqual(d1.updatedState.protectedHoursOnAC, 10.0, accuracy: 0.001)
        XCTAssertEqual(d1.updatedState.estimatedCyclesSaved, 0.20, accuracy: 0.005)

        // Partial charge +879 mAh (0.10 equivalent cycle) under 80% limit -> adds 0.10 * 0.55 = 0.055 cycles saved
        tel.uiSoc = 70
        tel.currentCapacityMah = 5121
        tel.isCharging = true
        let t2 = t1.addingTimeInterval(60)
        let d2 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: d1.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t2
        )
        let beforeCharge = d2.updatedState.estimatedCyclesSaved
        tel.uiSoc = 80
        tel.currentCapacityMah = 6000
        let t3 = t2.addingTimeInterval(1800) // 0.5 hr charging on AC
        let d3 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: d2.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t3
        )
        XCTAssertGreaterThan(d3.updatedState.estimatedCyclesSaved - beforeCharge, 0.055)

        // Disabled VoltGuard must not accumulate additional savings
        let disabledCfg = VoltGuardConfig(enabled: false, chargeLimitUI: 80)
        let dDisabled = controller.evaluate(
            telemetry: tel,
            config: disabledCfg,
            state: d3.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t3.addingTimeInterval(3600)
        )
        XCTAssertEqual(dDisabled.updatedState.estimatedCyclesSaved, d3.updatedState.estimatedCyclesSaved, accuracy: 0.0001)
        XCTAssertEqual(dDisabled.updatedState.protectedHoursOnAC, d3.updatedState.protectedHoursOnAC, accuracy: 0.0001)

        // FastJSON <-> Foundation round-trip for new DaemonStatus fields
        let status = DaemonStatus(
            telemetry: tel,
            config: cfg,
            estimatedCyclesSaved: 12.345,
            protectedHoursOnAC: 456.5,
            savingsTrackingSince: t0
        )
        let resp = IPCResponse(ok: true, status: status)
        let fastEncoded = VoltGuardCodec.encodeResponse(resp)
        let fDec = JSONDecoder(); fDec.dateDecodingStrategy = .iso8601
        let decodedFoundation = try fDec.decode(IPCResponse.self, from: fastEncoded)
        XCTAssertEqual(decodedFoundation.status?.estimatedCyclesSaved ?? -1, 12.345, accuracy: 0.0001)
        XCTAssertEqual(decodedFoundation.status?.protectedHoursOnAC ?? -1, 456.5, accuracy: 0.0001)
        XCTAssertEqual(decodedFoundation.status?.savingsTrackingSince, t0)

        let decodedFast = try VoltGuardCodec.decodeResponse(from: fastEncoded)
        XCTAssertEqual(decodedFast.status?.estimatedCyclesSaved ?? -1, 12.345, accuracy: 0.0001)
        XCTAssertEqual(decodedFast.status?.protectedHoursOnAC ?? -1, 456.5, accuracy: 0.0001)
        XCTAssertEqual(decodedFast.status?.savingsTrackingSince, t0)
    }

    func testSharedMemoryWriterRejectsSymlinkAndGroupWritableFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voltguard-shm-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Symlink to victim file must be rejected without modifying victim
        let victimURL = dir.appendingPathComponent("victim.txt")
        let sentinel = Data("keep-me-intact".utf8)
        try sentinel.write(to: victimURL)
        let symlinkURL = dir.appendingPathComponent("evil.shm")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: victimURL)
        XCTAssertNil(SharedMemoryWriter(path: symlinkURL.path))
        XCTAssertEqual(try Data(contentsOf: victimURL), sentinel)

        // 2. Group-writable pre-existing file must be rejected without truncating
        let writableURL = dir.appendingPathComponent("writable.shm")
        try sentinel.write(to: writableURL)
        XCTAssertEqual(chmod(writableURL.path, 0o664), 0)
        XCTAssertNil(SharedMemoryWriter(path: writableURL.path))
        XCTAssertEqual(try Data(contentsOf: writableURL), sentinel)
    }

    func testScheduleCatchUpHandlesDSTSpringForwardAndFallBack() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        // 1. Spring-forward: 2026-03-08 02:30 never exists in America/New_York (clocks jump 02:00 -> 03:00).
        let springSched = ChargeSchedule(
            name: "Spring Nonexistent",
            enabled: true,
            weekdays: [1], // Sunday
            hour: 2,
            minute: 30,
            action: .setLimit,
            limitValue: 65
        )
        let springCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [springSched])
        let tel = BatteryTelemetry(uiSoc: 70, rawSoc: 67, externalConnected: true)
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
        XCTAssertEqual(s1.updatedConfig.chargeLimitUI, 80, "Nonexistent spring-forward local time must not fire")

        // 2. Fall-back: 2026-11-01 01:30 occurs twice (05:30Z EDT and 06:30Z EST).
        //    Start sleep at 05:45Z (01:45 EDT) and wake at 07:15Z (02:15 EST) so ONLY the second 01:30 falls in-window.
        let fallSched = ChargeSchedule(
            name: "Fall Repeated",
            enabled: true,
            weekdays: [1], // Sunday
            hour: 1,
            minute: 30,
            action: .setLimit,
            limitValue: 60
        )
        let fallCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, schedules: [fallSched])
        // 2026-11-01 05:45:00 UTC = 01:45 EDT (after first 01:30 EDT, before second 01:30 EST at 06:30 UTC)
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
        XCTAssertEqual(f1.updatedConfig.chargeLimitUI, 60, "Second fall-back occurrence inside catch-up window must fire")

        // 3. Fall-back same-local-minute boundary: prior eval at 01:15 EDT (05:15Z) and wake at
        //    01:15 EST (06:15Z) share the same local minute key ("2026-11-01-01-15") but are 60 min apart,
        //    so a missed schedule at 01:30 EDT (05:30Z) must still be caught up.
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
        XCTAssertEqual(g1.updatedConfig.chargeLimitUI, 60, "Same-local-minute DST wake must still catch up missed 01:30 EDT schedule")
    }

    func testSavingsDoesNotCreditPriorUnprotectedBatteryDisabledOrRestartIntervals() throws {
        let t0 = Date(timeIntervalSince1970: 1_797_832_000)
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, hardwareOffset: 3)

        // 1. Overnight on battery (10h), then plug into AC -> must credit 0 hours/cycles for the battery interval
        let onBattery = BatteryTelemetry(
            uiSoc: 70, rawSoc: 67, currentCapacityMah: 5250, maxCapacityMah: 7500,
            designCapacityMah: 8790, temperatureC: 30.0, externalConnected: false, isCharging: false
        )
        let onAC = BatteryTelemetry(
            uiSoc: 70, rawSoc: 67, currentCapacityMah: 5250, maxCapacityMah: 7500,
            designCapacityMah: 8790, temperatureC: 30.0, externalConnected: true, isCharging: false
        )
        let b0 = controller.evaluate(telemetry: onBattery, config: cfg, state: ControllerRuntimeState(), ch0jCapability: .restrictedByOS, now: t0)
        let b1 = controller.evaluate(telemetry: onAC, config: cfg, state: b0.updatedState, ch0jCapability: .restrictedByOS, now: t0.addingTimeInterval(10 * 3600))
        XCTAssertEqual(b1.updatedState.protectedHoursOnAC, 0.0, accuracy: 0.0001)
        XCTAssertEqual(b1.updatedState.estimatedCyclesSaved, 0.0, accuracy: 0.0001)

        // 2. Disabled for 5h on AC, then re-enabled -> must credit 0
        let disabledCfg = VoltGuardConfig(enabled: false, chargeLimitUI: 80, hardwareOffset: 3)
        let e0 = controller.evaluate(telemetry: onAC, config: disabledCfg, state: ControllerRuntimeState(), ch0jCapability: .restrictedByOS, now: t0)
        let e1 = controller.evaluate(telemetry: onAC, config: cfg, state: e0.updatedState, ch0jCapability: .restrictedByOS, now: t0.addingTimeInterval(5 * 3600))
        XCTAssertEqual(e1.updatedState.protectedHoursOnAC, 0.0, accuracy: 0.0001)
        XCTAssertEqual(e1.updatedState.estimatedCyclesSaved, 0.0, accuracy: 0.0001)

        // 3. Invalid telemetry resets baseline so downtime/glitch interval is not credited
        let inv = BatteryTelemetry(isSampleValid: false, hasSocReading: false, uiSoc: 0, externalConnected: false)
        let p0 = controller.evaluate(telemetry: onAC, config: cfg, state: ControllerRuntimeState(), ch0jCapability: .restrictedByOS, now: t0)
        let pInv = controller.evaluate(telemetry: inv, config: cfg, state: p0.updatedState, ch0jCapability: .restrictedByOS, now: t0.addingTimeInterval(60))
        XCTAssertNil(pInv.updatedState.lastSavingsSampleAt)
        let pAfter = controller.evaluate(telemetry: onAC, config: cfg, state: pInv.updatedState, ch0jCapability: .restrictedByOS, now: t0.addingTimeInterval(4 * 3600))
        XCTAssertEqual(pAfter.updatedState.protectedHoursOnAC, 0.0, accuracy: 0.0001)

        // 4. Persisted/decoded ControllerRuntimeState (daemon restart) drops transient sampling baseline
        let encoded = try JSONEncoder().encode(p0.updatedState)
        let restored = try JSONDecoder().decode(ControllerRuntimeState.self, from: encoded)
        XCTAssertNil(restored.lastSavingsSampleAt)
        let afterRestart = controller.evaluate(telemetry: onAC, config: cfg, state: restored, ch0jCapability: .restrictedByOS, now: t0.addingTimeInterval(6 * 3600))
        XCTAssertEqual(afterRestart.updatedState.protectedHoursOnAC, 0.0, accuracy: 0.0001)
    }

    func testUpdateCheckerVersionComparison() {
        XCTAssertEqual(UpdateChecker.normalizeVersion("v1.2.3"), "1.2.3")
        XCTAssertEqual(UpdateChecker.normalizeVersion(" 1.2.3 "), "1.2.3")

        XCTAssertTrue(UpdateChecker.isVersion("1.2.1", newerThan: "1.2.0"))
        XCTAssertTrue(UpdateChecker.isVersion("v1.3.0", newerThan: "1.2.9"))
        XCTAssertTrue(UpdateChecker.isVersion("2.0.0", newerThan: "1.99.99"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0", newerThan: "1.2.0-rc1"))

        XCTAssertFalse(UpdateChecker.isVersion("1.2.0", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("v1.2.0", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.1.9", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.0-beta1", newerThan: "1.2.0"))

        // SemVer 2.0.0 build metadata must be ignored for precedence (M8)
        XCTAssertEqual(UpdateChecker.SemanticVersion("1.2.3+build.5"), UpdateChecker.SemanticVersion("1.2.3"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.3+build.5", newerThan: "1.2.3"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.3", newerThan: "1.2.3+build.5"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.4+20261223", newerThan: "1.2.3+build.99"))

        // Deterministic SemVer prerelease ordering: numeric < alphanumeric, numeric compared numerically
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-rc.10", newerThan: "1.2.0-rc.2"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-beta", newerThan: "1.2.0-1"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-alpha.1", newerThan: "1.2.0-alpha"))

        // Malformed tags must be rejected rather than coerced to 0
        XCTAssertNil(UpdateChecker.SemanticVersion("not-a-version"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.abc"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.3+"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.3-"))
        XCTAssertFalse(UpdateChecker.isVersion("not-a-version", newerThan: "0.0.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.abc", newerThan: "1.2.0"))
    }

    func testCachedTemperatureCannotClearHeatProtectionLatch() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0
        )

        // Fresh 41°C reading trips heat protection latch
        let hotFresh = BatteryTelemetry(
            uiSoc: 60,
            rawSoc: 57,
            temperatureC: 41.0,
            hasTemperatureReading: true,
            temperatureIsFresh: true,
            externalConnected: true,
            isCharging: true
        )
        let dHot = controller.evaluate(
            telemetry: hotFresh,
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(dHot.updatedState.heatPaused)
        XCTAssertEqual(dHot.mode, .heatProtected)

        // Cached 30°C reading (temperatureIsFresh == false) MUST NOT clear the latch
        let coolCached = BatteryTelemetry(
            uiSoc: 60,
            rawSoc: 57,
            temperatureC: 30.0,
            hasTemperatureReading: true,
            temperatureIsFresh: false,
            externalConnected: true,
            isCharging: false
        )
        let dCached = controller.evaluate(
            telemetry: coolCached,
            config: cfg,
            state: dHot.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(dCached.updatedState.heatPaused, "Cached temperature must not release active heat protection")
        XCTAssertEqual(dCached.mode, .heatProtected)

        // Fresh 35°C reading clears the latch cleanly
        let coolFresh = BatteryTelemetry(
            uiSoc: 60,
            rawSoc: 57,
            temperatureC: 35.0,
            hasTemperatureReading: true,
            temperatureIsFresh: true,
            externalConnected: true,
            isCharging: true
        )
        let dResumed = controller.evaluate(
            telemetry: coolFresh,
            config: cfg,
            state: dCached.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(dResumed.updatedState.heatPaused)
        XCTAssertEqual(dResumed.targetBclm, 77)
        XCTAssertEqual(dResumed.mode, .charging)
    }

    func testSavingsDoesNotCreditFailedHardwareEnforcement() {
        let t0 = Date(timeIntervalSince1970: 1_797_832_000)
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, hardwareOffset: 3)
        let tel = BatteryTelemetry(
            uiSoc: 80,
            rawSoc: 77,
            currentCapacityMah: 6000,
            maxCapacityMah: 7500,
            designCapacityMah: 8790,
            temperatureC: 32.0,
            externalConnected: true,
            isCharging: false
        )

        var d0 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0,
            applySavings: false
        )
        BatteryController.updateSavingsStats(telemetry: tel, decision: &d0, hardwareEnforced: true, now: t0)

        // 5 hours later, hardware write/readback failed -> must credit 0
        let t1 = t0.addingTimeInterval(5 * 3600)
        var d1 = controller.evaluate(
            telemetry: tel,
            config: cfg,
            state: d0.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t1,
            applySavings: false
        )
        BatteryController.updateSavingsStats(telemetry: tel, decision: &d1, hardwareEnforced: false, now: t1)
        XCTAssertEqual(d1.updatedState.protectedHoursOnAC, 0.0, accuracy: 0.0001)
        XCTAssertEqual(d1.updatedState.estimatedCyclesSaved, 0.0, accuracy: 0.0001)
    }

    func testSMCKeyDataLayoutOffsetsAndShortResponseValidation() {
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.alignment, 4)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.key), 0)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.vers), 4)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.pLimitData), 12)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.result), 40)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.status), 41)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCKeyData_t>.offset(of: \.bytes), 48)

        // Short outSize must throw invalidDataSize even if kr == kIOReturnSuccess and result == 0
        XCTAssertThrowsError(try SMCClient.validateResult(key: "BCLM", kr: kIOReturnSuccess, result: 0, outSize: 40)) { error in
            guard case SMCError.invalidDataSize(let key, let expected, let actual) = error else {
                XCTFail("Expected invalidDataSize, got \(error)")
                return
            }
            XCTAssertEqual(key, "BCLM")
            XCTAssertEqual(expected, 80)
            XCTAssertEqual(actual, 40)
        }
        XCTAssertNoThrow(try SMCClient.validateResult(key: "BCLM", kr: kIOReturnSuccess, result: 0, outSize: 80))
    }

    func testSMCResultDistinguishesSuccessFromPermissionAndDeviceErrors() {
        func validate(_ result: UInt8, kr: kern_return_t = kIOReturnSuccess) throws {
            try SMCClient.validateResult(key: "CH0J", kr: kr, result: result, outSize: 80)
        }

        XCTAssertNoThrow(try validate(0))
        for kr in [kIOReturnNotPrivileged, kIOReturnNotPermitted] {
            XCTAssertThrowsError(try validate(0, kr: kr)) { error in
                guard case SMCError.notPrivileged = error else {
                    return XCTFail("Expected permission denial for \(kr), got \(error)")
                }
            }
        }
        XCTAssertThrowsError(try validate(0x85)) { error in
            guard case SMCError.notPrivileged = error else {
                return XCTFail("Expected a non-writable key, got \(error)")
            }
        }
        XCTAssertThrowsError(try validate(0x84)) { error in
            guard case SMCError.keyNotFound("CH0J") = error else {
                return XCTFail("Expected a missing CH0J key, got \(error)")
            }
        }
        XCTAssertThrowsError(try validate(0x01)) { error in
            guard case SMCError.smcFailure("CH0J", kIOReturnSuccess, 0x01) = error else {
                return XCTFail("Expected the original SMC failure, got \(error)")
            }
        }
    }

    func testSharedMemoryWriterEnforcesExclusiveOwnership() {
        let shmPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("voltguard-lock-\(UUID().uuidString).shm").path
        defer { _ = unlink(shmPath) }

        guard let first = SharedMemoryWriter(path: shmPath) else {
            XCTFail("First SharedMemoryWriter should succeed")
            return
        }
        // Second writer on the same live file must be rejected via flock(LOCK_EX | LOCK_NB)
        XCTAssertNil(SharedMemoryWriter(path: shmPath), "Duplicate writer must be rejected while first writer holds lock")

        first.close(unlinkFile: false)

        // Once closed, a new writer can acquire exclusive ownership cleanly
        guard let second = SharedMemoryWriter(path: shmPath) else {
            XCTFail("Second SharedMemoryWriter should succeed after first closes")
            return
        }
        second.close(unlinkFile: true)
    }

    func testFastJSONRejectsMalformedUTF8AndUnescapedControlCharsAndRoundTripsNewFields() throws {
        // 1. Unescaped control character (0x0A newline) inside JSON string must fail
        let rawControl = Data("{\"ok\":true,\"message\":\"line1\nline2\"}".utf8)
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: rawControl))

        // 2. Invalid UTF-8 byte sequence (0xFF 0xFE) inside JSON string must fail
        var badUTF8 = Data("{\"ok\":true,\"message\":\"".utf8)
        badUTF8.append(contentsOf: [0xFF, 0xFE])
        badUTF8.append(Data("\"}".utf8))
        XCTAssertThrowsError(try VoltGuardCodec.decodeResponse(from: badUTF8))

        // 3. Valid \uXXXX surrogate pair falls back cleanly to Foundation and matches Foundation decode
        let surrogateJSON = Data("{\"ok\":true,\"message\":\"Hi \\uD83D\\uDD0B\"}".utf8)
        let decodedSurrogate = try VoltGuardCodec.decodeResponse(from: surrogateJSON)
        XCTAssertEqual(decodedSurrogate.message, "Hi 🔋")

        // 4. Round-trip temperatureIsFresh + lastPersistenceError
        let status = DaemonStatus(
            telemetry: BatteryTelemetry(
                temperatureC: 35.0,
                hasTemperatureReading: true,
                temperatureIsFresh: false
            ),
            lastPersistenceError: "Disk full"
        )
        let encoded = VoltGuardCodec.encodeResponse(IPCResponse(ok: true, status: status))
        let decodedFast = try VoltGuardCodec.decodeResponse(from: encoded)
        XCTAssertEqual(decodedFast.status?.telemetry.temperatureIsFresh, false)
        XCTAssertEqual(decodedFast.status?.lastPersistenceError, "Disk full")

        let fDec = JSONDecoder(); fDec.dateDecodingStrategy = .iso8601
        let decodedFoundation = try fDec.decode(IPCResponse.self, from: encoded)
        XCTAssertEqual(decodedFoundation.status?.telemetry.temperatureIsFresh, false)
        XCTAssertEqual(decodedFoundation.status?.lastPersistenceError, "Disk full")
    }

    func testIPCBufferDrainResetsStartIndexAndCompactsPartialSlices() {
        // 1. Repeated full writeBuffer drains must reset startIndex to 0 rather than marching forward.
        var writeBuffer = Data()
        let responsePayload = Data(repeating: 0x41, count: 1500)
        for _ in 0..<2000 {
            writeBuffer.append(responsePayload)
            writeBuffer.consumeLeadingBytes(responsePayload.count)
        }
        XCTAssertTrue(writeBuffer.isEmpty)
        XCTAssertEqual(writeBuffer.startIndex, 0)

        // 2. Repeated newline-delimited readBuffer pops must reset startIndex to 0 when drained.
        var readBuffer = Data()
        let linePayload = Data("{\"getStatus\":{}}\n".utf8)
        for _ in 0..<2000 {
            readBuffer.append(linePayload)
            let frame = readBuffer.popNewlineFrame()
            XCTAssertEqual(frame, Data("{\"getStatus\":{}}".utf8))
        }
        XCTAssertTrue(readBuffer.isEmpty)
        XCTAssertEqual(readBuffer.startIndex, 0)

        // 3. Pipelined traffic where a trailing partial fragment keeps the buffer non-empty must compact.
        var pipelined = Data("{\"seq\":0}".utf8)
        let suffixAndNext = Data("\n{\"seq\":1}".utf8)
        for _ in 0..<1000 {
            pipelined.append(suffixAndNext)
            let frame = pipelined.popNewlineFrame()
            XCTAssertNotNil(frame)
            XCTAssertLessThan(pipelined.startIndex, 4096)
        }
        XCTAssertEqual(String(data: pipelined, encoding: .utf8), "{\"seq\":1}")
    }
    // MARK: - Apple Silicon Support Tests

    func testAppleSiliconFirmwareUInt32LECodecAndPowerUISnap() throws {
        XCTAssertEqual(try SMCClient.decodeUInt32LE([0x32, 0x00, 0x00, 0x00], key: "bfE0"), 50)
        XCTAssertEqual(try SMCClient.decodeUInt32LE([0x50, 0x00, 0x00, 0x00], key: "bfD0"), 80)

        let enc50 = SMCClient.encodeUInt32LE(50)
        XCTAssertEqual([enc50.0, enc50.1, enc50.2, enc50.3], [0x32, 0x00, 0x00, 0x00])
        let enc80 = SMCClient.encodeUInt32LE(80)
        XCTAssertEqual([enc80.0, enc80.1, enc80.2, enc80.3], [0x50, 0x00, 0x00, 0x00])

        XCTAssertThrowsError(try SMCClient.decodeUInt32LE([0x50, 0x00], key: "bfD0"))

        XCTAssertEqual(PowerUIClient.snapLimit(82, to: [80, 85, 90, 95, 100]), 80)
        XCTAssertEqual(PowerUIClient.snapLimit(83, to: [80, 85, 90, 95, 100]), 85)
        XCTAssertEqual(PowerUIClient.snapLimit(60, to: [80, 85, 90, 95, 100]), 80)
        XCTAssertEqual(PowerUIClient.snapLimit(72, to: []), 72)
    }

    func testBatteryReaderResolveCapacitiesIntelAppleSiliconAndMacOS27() {
        // 1. Intel T2: LegacyBatteryInfo reports true mAh
        let intel = BatteryReader.resolveCapacities(
            legacyCurrent: 6366,
            legacyCapacity: 7355,
            topAppleRawCurrent: 6366,
            topAppleRawMax: 7355,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: 91,
            batteryDataRawSoc: 87
        )
        XCTAssertEqual(intel.maxCapacityMah, 7355)
        XCTAssertEqual(intel.currentCapacityMah, 6366)
        XCTAssertEqual(intel.uiSoc, 91)
        XCTAssertEqual(intel.rawSoc, 87)

        // 2. Apple Silicon (macOS 14-26): LegacyBatteryInfo reports percentage (0..100), real mAh in AppleRaw*
        let asLegacy = BatteryReader.resolveCapacities(
            legacyCurrent: 78,
            legacyCapacity: 100,
            topAppleRawCurrent: 4700,
            topAppleRawMax: 6075,
            topNominalChargeCapacity: 6100,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(asLegacy.maxCapacityMah, 6075)
        XCTAssertEqual(asLegacy.currentCapacityMah, 4700)
        XCTAssertEqual(asLegacy.uiSoc, 78)
        XCTAssertEqual(asLegacy.rawSoc, 78)

        // 3. macOS 27: top-level AppleRawMaxCapacity absent, mAh moved into BatteryData
        let macos27 = BatteryReader.resolveCapacities(
            legacyCurrent: 80,
            legacyCapacity: 100,
            topAppleRawCurrent: nil,
            topAppleRawMax: nil,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: 4600,
            batteryDataAppleRawMax: 5750,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(macos27.maxCapacityMah, 5750)
        XCTAssertEqual(macos27.currentCapacityMah, 4600)
        XCTAssertEqual(macos27.uiSoc, 80)

        // 4. Missing AppleRaw* with scaled 100 in LegacyBatteryInfo must NOT report 100 mAh
        let pctOnly = BatteryReader.resolveCapacities(
            legacyCurrent: 65,
            legacyCapacity: 100,
            topAppleRawCurrent: nil,
            topAppleRawMax: nil,
            topNominalChargeCapacity: nil,
            batteryDataAppleRawCurrent: nil,
            batteryDataAppleRawMax: nil,
            batteryDataUISoc: nil,
            batteryDataRawSoc: nil
        )
        XCTAssertEqual(pctOnly.maxCapacityMah, 0)
        XCTAssertEqual(pctOnly.currentCapacityMah, 0)
        XCTAssertEqual(pctOnly.uiSoc, 65)
    }

    func testAppleSiliconBackendsOffsetSailingSleepFirmwareAndPowerUI() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3, // Ignored on Apple Silicon
            sailingModeEnabled: true,
            sailingDifference: 5, // 75%..80%
            enforceOnSleepWake: true
        )

        // 1. Hardware offset ignored on Apple Silicon (targetBclm = 80, NOT 77)
        let ch0bCharge = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCH0B
        )
        XCTAssertEqual(ch0bCharge.targetBclm, 80)
        XCTAssertTrue(ch0bCharge.targetChargingEnabled)
        XCTAssertTrue(ch0bCharge.statusNote.contains("CH0B"))

        // 2. Binary switch sailing latch / unlatch (CHTE)
        let chteHit = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80, isCharging: false),
            config: cfg,
            state: ch0bCharge.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(chteHit.updatedState.sailingHolding)
        XCTAssertFalse(chteHit.targetChargingEnabled)
        XCTAssertEqual(chteHit.targetBclm, 75)

        let chteHold = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 77, isCharging: false),
            config: cfg,
            state: chteHit.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(chteHold.updatedState.sailingHolding)
        XCTAssertFalse(chteHold.targetChargingEnabled)

        let chteResume = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, isCharging: true),
            config: cfg,
            state: chteHold.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(chteResume.updatedState.sailingHolding)
        XCTAssertTrue(chteResume.targetChargingEnabled)

        // 3. Binary switch pre-sleep safety disables charging even while below limit
        var dischargeCfg = cfg
        dischargeCfg.dischargeTargetUI = 50
        let chteSleep = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 65, externalConnected: true, isCharging: true),
            config: dischargeCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE,
            isSleeping: true
        )
        XCTAssertFalse(chteSleep.targetChargingEnabled)
        XCTAssertFalse(chteSleep.targetCh0j)

        // 4. Firmware backend enforces hysteresis window (75..80) and disables cleanly when off
        let fwActive = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 76, externalConnected: true, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconFirmware
        )
        XCTAssertTrue(fwActive.targetFirmwareActive)
        XCTAssertEqual(fwActive.targetFirmwareLower, 75)
        XCTAssertEqual(fwActive.targetFirmwareUpper, 80)

        var offCfg = cfg
        offCfg.enabled = false
        let fwOff = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 76, externalConnected: true),
            config: offCfg,
            state: fwActive.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconFirmware
        )
        XCTAssertFalse(fwOff.targetFirmwareActive)
        XCTAssertTrue(fwOff.targetChargingEnabled)

        // 5. PowerUI backend does not engage sailing window
        let pui = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 80, externalConnected: true, isCharging: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI
        )
        XCTAssertFalse(pui.updatedState.sailingHolding)
        XCTAssertTrue(pui.targetFirmwareActive)
        XCTAssertEqual(pui.targetFirmwareUpper, 80)

        // 6. Heat protection, Pause, Top Up, Forced Discharge, Calibration on CHTE
        let heat = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 70, temperatureC: 42.0, externalConnected: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(heat.targetChargingEnabled)
        XCTAssertEqual(heat.mode, .heatProtected)

        var pauseCfg = cfg; pauseCfg.pauseChargingActive = true
        let paused = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 65, externalConnected: true),
            config: pauseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(paused.targetChargingEnabled)
        XCTAssertEqual(paused.mode, .pausedOnAC)

        var topUpCfg = cfg; topUpCfg.topUpActive = true
        let topUp = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
            config: topUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(topUp.targetChargingEnabled)
        XCTAssertFalse(topUp.targetFirmwareActive)
        XCTAssertEqual(topUp.mode, .topUp)

        let dis = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 75, externalConnected: true),
            config: dischargeCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(dis.targetChargingEnabled)
        XCTAssertTrue(dis.targetCh0j)
        XCTAssertEqual(dis.targetFirmwareUpper, 50)
        XCTAssertEqual(dis.targetFirmwareLower, 45)
        XCTAssertEqual(dis.mode, .discharging)

        var calCfg = cfg
        calCfg.calibration = CalibrationState(phase: .dischargingTo15, phaseStartedAt: Date(), holdDurationSeconds: 600)
        let cal = controller.evaluate(
            telemetry: makeTelemetry(uiSoc: 60, externalConnected: true),
            config: calCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(cal.targetChargingEnabled)
        XCTAssertTrue(cal.targetCh0j)
        XCTAssertEqual(cal.targetFirmwareUpper, 15)
        XCTAssertEqual(cal.targetFirmwareLower, 10)
    }

    func testAppleSiliconFieldsFastJSONAndSharedMemoryRoundTrip() throws {
        let shmPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("voltguard-as-\(UUID().uuidString).shm").path
        defer { _ = unlink(shmPath) }

        let status = DaemonStatus(
            daemonPid: getpid(),
            uptimeSeconds: 42,
            configRevision: 11,
            telemetry: BatteryTelemetry(
                uiSoc: 78,
                rawSoc: 78,
                smcChargingInhibited: true,
                smcFirmwareUpper: 80,
                smcFirmwareLower: 75
            ),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80),
            mode: .sailing,
            targetBclm: 75,
            sailingHolding: true,
            ch0jCapability: .supported,
            chargeControlBackend: .appleSiliconFirmware,
            adapterCutoffKey: .chie,
            chargingInhibited: true,
            supportedNativeLimits: [80, 85, 90, 95, 100]
        )

        // FastJSON <-> Foundation round-trip
        let resp = IPCResponse(ok: true, status: status)
        let fastEncoded = VoltGuardCodec.encodeResponse(resp)
        let fDec = JSONDecoder(); fDec.dateDecodingStrategy = .iso8601
        let decodedFoundation = try fDec.decode(IPCResponse.self, from: fastEncoded)
        XCTAssertEqual(decodedFoundation.status?.chargeControlBackend, .appleSiliconFirmware)
        XCTAssertEqual(decodedFoundation.status?.adapterCutoffKey, .chie)
        XCTAssertEqual(decodedFoundation.status?.chargingInhibited, true)
        XCTAssertEqual(decodedFoundation.status?.supportedNativeLimits, [80, 85, 90, 95, 100])
        XCTAssertEqual(decodedFoundation.status?.telemetry.smcChargingInhibited, true)
        XCTAssertEqual(decodedFoundation.status?.telemetry.smcFirmwareUpper, 80)
        XCTAssertEqual(decodedFoundation.status?.telemetry.smcFirmwareLower, 75)

        let decodedFast = try VoltGuardCodec.decodeResponse(from: fastEncoded)
        XCTAssertEqual(decodedFast.status?.chargeControlBackend, .appleSiliconFirmware)
        XCTAssertEqual(decodedFast.status?.adapterCutoffKey, .chie)
        XCTAssertEqual(decodedFast.status?.chargingInhibited, true)
        XCTAssertEqual(decodedFast.status?.supportedNativeLimits, [80, 85, 90, 95, 100])
        XCTAssertEqual(decodedFast.status?.telemetry.smcChargingInhibited, true)
        XCTAssertEqual(decodedFast.status?.telemetry.smcFirmwareUpper, 80)
        XCTAssertEqual(decodedFast.status?.telemetry.smcFirmwareLower, 75)

        // SharedMemory SeqLock round-trip
        guard let writer = SharedMemoryWriter(path: shmPath) else {
            XCTFail("Failed to create SharedMemoryWriter")
            return
        }
        let reader = SharedMemoryReader(path: shmPath)
        defer {
            reader.close()
            writer.close(unlinkFile: true)
        }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        writer.publish(
            status: status,
            encodedStatusJSON: VoltGuardCodec.encodeStatus(status),
            startedAtUptimeNs: nowNs,
            updatedAtUptimeNs: nowNs,
            lastFullSMCUptimeNs: nowNs,
            lastPowerUptimeNs: nowNs
        )
        let snap = try XCTUnwrap(reader.readFastSnapshot())
        XCTAssertEqual(snap.chargeControlBackend, .appleSiliconFirmware)
        XCTAssertEqual(snap.adapterCutoffKey, .chie)
        XCTAssertTrue(snap.chargingInhibited)
    }
}
