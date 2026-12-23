import Foundation
import XCTest
@testable import VoltGuardCore

final class HeatProtectionTests: XCTestCase {
    private let controller = BatteryController()

    func testHeatProtectionHysteresisAndClearsCH0J() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0,
            dischargeTargetUI: 50
        )

        let belowLimit = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 39.9),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertEqual(belowLimit.mode, .discharging)
        XCTAssertTrue(belowLimit.targetCh0j)

        let hot = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 40.0),
            config: config,
            state: belowLimit.updatedState,
            ch0jCapability: .supported
        )
        XCTAssertTrue(hot.updatedState.heatPaused)
        XCTAssertEqual(hot.mode, .heatProtected)
        XCTAssertFalse(hot.targetCh0j)
        XCTAssertEqual(hot.targetBclm, 62) // inhibitBclm(70) = 62
        XCTAssertFalse(hot.preventSleep)

        let warm = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 38.0, externalConnected: true),
            config: config,
            state: hot.updatedState,
            ch0jCapability: .supported
        )
        XCTAssertTrue(warm.updatedState.heatPaused)
        XCTAssertEqual(warm.mode, .heatProtected)
        XCTAssertFalse(warm.targetCh0j)

        let cool = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 36.0, externalConnected: true),
            config: config,
            state: warm.updatedState,
            ch0jCapability: .supported
        )
        XCTAssertFalse(cool.updatedState.heatPaused)
        XCTAssertEqual(cool.mode, .discharging)
        XCTAssertTrue(cool.targetCh0j)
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
        let hotDecision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 45, temperatureC: 42.0, externalConnected: true),
            config: hotTopUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(hotDecision.updatedState.heatPaused)
        XCTAssertEqual(hotDecision.targetBclm, 37)

        let invalidSample = CoreTestSupport.makeTelemetry(
            isSampleValid: false,
            hasSocReading: false,
            uiSoc: 0,
            externalConnected: true
        )
        let duringInvalid = controller.evaluate(
            telemetry: invalidSample,
            config: hotDecision.updatedConfig,
            state: hotDecision.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(duringInvalid.targetBclm, 37)
        XCTAssertEqual(duringInvalid.mode, .heatProtected)
        XCTAssertTrue(duringInvalid.updatedState.heatPaused)

        let missingTemp = CoreTestSupport.makeTelemetry(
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

        let pauseCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, pauseChargingActive: true)
        let paused = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 50, externalConnected: true),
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

    func testCachedTemperatureCannotClearHeatProtectionLatch() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0
        )
        let hotFresh = CoreTestSupport.makeTelemetry(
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

        let coolCached = CoreTestSupport.makeTelemetry(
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
        XCTAssertTrue(dCached.updatedState.heatPaused)
        XCTAssertEqual(dCached.mode, .heatProtected)

        let coolFresh = CoreTestSupport.makeTelemetry(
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

    func testSleepPreservesHeatAndPauseChargeInhibition() {
        let pausedCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, pauseChargingActive: true)
        let pausedSleep = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 50, externalConnected: true),
            config: pausedCfg,
            state: ControllerRuntimeState(pausedBaselineSoc: 50),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertEqual(pausedSleep.targetBclm, 42)
        XCTAssertFalse(pausedSleep.targetCh0j)
        XCTAssertFalse(pausedSleep.preventSleep)

        let hotTopUpCfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0,
            topUpActive: true
        )
        let hotSleep = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 42.0, externalConnected: true),
            config: hotTopUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertEqual(hotSleep.targetBclm, 62)
        XCTAssertTrue(hotSleep.updatedState.heatPaused)
        XCTAssertFalse(hotSleep.targetCh0j)
    }

    func testHeatProtectionTakesPrecedenceOverCalibrationAndTopUp() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 39.0,
            heatProtectionResumeTempC: 35.0,
            topUpActive: true,
            calibration: CalibrationState(
                phase: .chargingTo100,
                phaseStartedAt: CoreTestSupport.baseDate,
                holdDurationSeconds: 600
            )
        )
        let hot = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 65, temperatureC: 41.0, externalConnected: true, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertEqual(hot.mode, .heatProtected)
        XCTAssertTrue(hot.updatedState.heatPaused)
        XCTAssertFalse(hot.targetCh0j)
        XCTAssertFalse(hot.targetChargingEnabled)
        XCTAssertEqual(hot.targetBclm, 57) // inhibitBclm(65) = 57
    }

    func testDisablingHeatProtectionClearsActiveLatch() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            heatProtectionEnabled: false
        )
        let resumed = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 60, temperatureC: 46.0, externalConnected: true, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(heatPaused: true),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(resumed.updatedState.heatPaused)
        XCTAssertEqual(resumed.mode, .charging)
        XCTAssertEqual(resumed.targetBclm, 77)
    }

    func testHeatThresholdClampingEnsuresHysteresisGap() {
        let clamped = VoltGuardConfig(
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 38.0,
            heatProtectionResumeTempC: 42.0 // above max -> must clamp below max
        ).clamped()
        XCTAssertLessThan(clamped.heatProtectionResumeTempC, clamped.heatProtectionMaxTempC)
        XCTAssertGreaterThanOrEqual(clamped.heatProtectionMaxTempC, VoltGuardConfig.Limits.heatMaxTempRange.lowerBound)
        XCTAssertLessThanOrEqual(clamped.heatProtectionMaxTempC, VoltGuardConfig.Limits.heatMaxTempRange.upperBound)
    }

    func testZeroTemperatureWithMissingFlagNeverTripsHeatProtection() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 36.0
        )
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 50, temperatureC: 0.0, hasTemperatureReading: false, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(d.updatedState.heatPaused)
        XCTAssertEqual(d.mode, .charging)
    }
}
