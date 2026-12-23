import Foundation
import XCTest
@testable import VoltGuardCore

final class ChargeLimitAndSailingTests: XCTestCase {
    private let controller = BatteryController()

    func testChargeLimitHardwareOffsetMapping() {
        var config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: false
        )

        let decision80 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 60, isCharging: true),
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
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 90, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(decision100.targetBclm, 100)
        XCTAssertFalse(decision100.targetCh0j)
        XCTAssertEqual(decision100.mode, .charging)
    }

    func testHardwareOffsetClampingAndMinimumBCLMFloor() {
        let lowLimit = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 5, // clamped to 20
            hardwareOffset: 15 // clamped to 5
        ).clamped()
        XCTAssertEqual(lowLimit.chargeLimitUI, 20)
        XCTAssertEqual(lowLimit.hardwareOffset, 5)
        XCTAssertEqual(lowLimit.effectiveHardwareLimitForTarget, 15)

        let zeroOffset = VoltGuardConfig(enabled: true, chargeLimitUI: 75, hardwareOffset: -4).clamped()
        XCTAssertEqual(zeroOffset.hardwareOffset, 0)
        XCTAssertEqual(zeroOffset.effectiveHardwareLimitForTarget, 75)

        let overLimit = VoltGuardConfig(enabled: true, chargeLimitUI: 140, hardwareOffset: 3).clamped()
        XCTAssertEqual(overLimit.chargeLimitUI, 100)
        XCTAssertEqual(overLimit.effectiveHardwareLimitForTarget, 100)
    }

    func testDisabledRestoresAppleDefault() {
        let config = VoltGuardConfig(enabled: false, chargeLimitUI: 70)
        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80),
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

    func testSailingModeLatchAndUnlatch() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5 // 75%..80%
        )

        let d1 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 78, isCharging: true),
            config: config,
            state: ControllerRuntimeState(sailingHolding: false),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(d1.updatedState.sailingHolding)
        XCTAssertEqual(d1.targetBclm, 77)
        XCTAssertEqual(d1.mode, .charging)

        let d2 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, isCharging: false),
            config: config,
            state: d1.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(d2.updatedState.sailingHolding)
        XCTAssertEqual(d2.targetBclm, 72)
        XCTAssertEqual(d2.mode, .sailing)

        let d3 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 77, isCharging: false),
            config: config,
            state: d2.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(d3.updatedState.sailingHolding)
        XCTAssertEqual(d3.targetBclm, 72)
        XCTAssertEqual(d3.mode, .sailing)

        let d4 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, isCharging: true),
            config: config,
            state: d3.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(d4.updatedState.sailingHolding)
        XCTAssertEqual(d4.targetBclm, 77)
        XCTAssertEqual(d4.mode, .charging)
    }

    func testSailingInactiveAt100PercentAndClearsExistingLatch() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 100,
            sailingModeEnabled: true,
            sailingDifference: 10
        )
        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 95, externalConnected: true, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(sailingHolding: true),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(decision.updatedState.sailingHolding)
        XCTAssertEqual(decision.targetBclm, 100)
        XCTAssertEqual(decision.mode, .charging)
    }

    func testCentralizedLimitsAndSailingLowerBound() {
        let cfg = VoltGuardConfig(chargeLimitUI: 25, sailingDifference: 15)
        XCTAssertEqual(cfg.sailingLowerBound(), 20)
        XCTAssertEqual(VoltGuardConfig.Limits.chargeLimitRange, 20...100)
        XCTAssertEqual(VoltGuardConfig.Limits.sailingDifferenceRange, 5...80)
        XCTAssertEqual(VoltGuardConfig.Limits.sailingDifferenceStep, 5)

        let cfg80 = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 60)
        XCTAssertEqual(cfg80.sailingLowerBound(), 20)
        XCTAssertEqual(cfg80.maxSteppedSailingDifference(), 60)
        XCTAssertNil(cfg80.nextSailingDifference(increment: true))
        XCTAssertEqual(cfg80.nextSailingDifference(increment: false), 55)

        let cfg95 = VoltGuardConfig(chargeLimitUI: 95, sailingDifference: 75)
        XCTAssertEqual(cfg95.sailingLowerBound(), 20)
        XCTAssertEqual(cfg95.maxSteppedSailingDifference(), 75)
        XCTAssertNil(cfg95.nextSailingDifference(increment: true))

        let cfg99 = VoltGuardConfig(chargeLimitUI: 99, sailingDifference: 75)
        XCTAssertEqual(cfg99.maxSteppedSailingDifference(), 80)
        XCTAssertEqual(cfg99.nextSailingDifference(increment: true), 80)
        XCTAssertEqual(VoltGuardConfig(chargeLimitUI: 99, sailingDifference: 80).sailingLowerBound(), 20)

        let cfgOdd = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 8)
        XCTAssertEqual(cfgOdd.nextSailingDifference(increment: true), 10)
        XCTAssertEqual(cfgOdd.nextSailingDifference(increment: false), 5)

        let cfgMin = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 5)
        XCTAssertNil(cfgMin.nextSailingDifference(increment: false))
        XCTAssertEqual(cfgMin.nextSailingDifference(increment: true), 10)

        let holdingAt20 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, isCharging: false),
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

        let cfgExplicit20 = VoltGuardConfig(chargeLimitUI: 80, sailingDifference: 60, sailingLowerBoundUI: 20)
        XCTAssertEqual(cfgExplicit20.sailingLowerBound(), 20)
        XCTAssertEqual(cfgExplicit20.sailingLowerBound(for: 90), 20)
        XCTAssertEqual(cfgExplicit20.maxSailingLowerBound(), 75)
        XCTAssertNil(cfgExplicit20.nextSailingLowerBound(increment: false))
        XCTAssertEqual(cfgExplicit20.nextSailingLowerBound(increment: true), 25)

        let cfgExplicit75 = VoltGuardConfig(chargeLimitUI: 80, sailingLowerBoundUI: 75)
        XCTAssertEqual(cfgExplicit75.sailingLowerBound(), 75)
        XCTAssertNil(cfgExplicit75.nextSailingLowerBound(increment: true))
        XCTAssertEqual(cfgExplicit75.nextSailingLowerBound(increment: false), 70)
        XCTAssertEqual(cfgExplicit75.sailingLowerBound(for: 60), 55)
        XCTAssertEqual(cfgExplicit75.nextSailingLowerBound(increment: false, for: 60), 50)
        XCTAssertNil(cfgExplicit75.nextSailingLowerBound(increment: true, for: 60))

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

        let cfg25 = VoltGuardConfig(chargeLimitUI: 25, sailingLowerBoundUI: 20)
        XCTAssertEqual(cfg25.sailingLowerBound(), 20)
        XCTAssertNil(cfg25.nextSailingLowerBound(increment: true))
        XCTAssertNil(cfg25.nextSailingLowerBound(increment: false))

        let at20 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 20, isCharging: false),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 20, hardwareOffset: 3, sailingModeEnabled: true, sailingLowerBoundUI: 20),
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(at20.updatedState.sailingHolding)
        XCTAssertEqual(at20.targetBclm, 17)
        XCTAssertEqual(at20.mode, .holdingOnAC)

        let holdingExplicit = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, isCharging: false),
            config: VoltGuardConfig(enabled: true, chargeLimitUI: 80, hardwareOffset: 3, sailingModeEnabled: true, sailingDifference: 5, sailingLowerBoundUI: 20),
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(holdingExplicit.updatedState.sailingHolding)
        XCTAssertEqual(holdingExplicit.targetBclm, 17)
        XCTAssertEqual(holdingExplicit.mode, .sailing)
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

        let sleepDecision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 72, externalConnected: true, isCharging: false),
            config: cfg,
            state: holdingState,
            ch0jCapability: .restrictedByOS,
            isSleeping: true
        )
        XCTAssertEqual(sleepDecision.targetBclm, 57)
        XCTAssertFalse(sleepDecision.targetCh0j)
        XCTAssertEqual(sleepDecision.mode, .sailing)

        let invalidTelemetry = CoreTestSupport.makeTelemetry(
            isSampleValid: false,
            hasSocReading: false,
            uiSoc: 0,
            externalConnected: true,
            isCharging: false
        )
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

    func testOnBatteryModeReportsCorrectTargetAndNoCutoff() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: false
        )
        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 64, externalConnected: false, isCharging: false),
            config: cfg,
            state: ControllerRuntimeState(sailingHolding: true),
            ch0jCapability: .supported
        )
        XCTAssertEqual(decision.mode, .onBattery)
        XCTAssertEqual(decision.targetBclm, 77)
        XCTAssertFalse(decision.targetCh0j)
        XCTAssertFalse(decision.preventSleep)
    }

    func testSailingOnBatteryAtOrBelowLowerBoundUnlatches() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 10
        )
        let holding = ControllerRuntimeState(sailingHolding: true)
        let onBatteryLow = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 68, externalConnected: false),
            config: cfg,
            state: holding,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertFalse(onBatteryLow.updatedState.sailingHolding)
        XCTAssertEqual(onBatteryLow.mode, .onBattery)
    }

    func testHoldingAtLimitOnACDoesNotPreventSleep() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: false,
            preventSleepDuringActiveOps: true
        )
        let decision = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, externalConnected: true, isCharging: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(decision.mode, .holdingOnAC)
        XCTAssertEqual(decision.targetBclm, 77)
        XCTAssertFalse(decision.targetCh0j)
        XCTAssertFalse(decision.preventSleep)
    }

    func testConfigPatchRoundTripAndPreservation() {
        let patch = ConfigPatch(
            expectedRevision: 9,
            enabled: true,
            chargeLimitUI: 75,
            hardwareOffset: 2,
            sailingModeEnabled: true,
            sailingDifference: 10,
            sailingLowerBoundUI: 65,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 42.0,
            heatProtectionResumeTempC: 37.0,
            topUpAutoRevertMinutes: 90,
            enforceOnSleepWake: false,
            preventSleepDuringActiveOps: false
        )
        XCTAssertEqual(patch.expectedRevision, 9)
        XCTAssertEqual(patch.chargeLimitUI, 75)
        XCTAssertEqual(patch.sailingLowerBoundUI, 65)
        XCTAssertEqual(patch.topUpAutoRevertMinutes, 90)
        XCTAssertEqual(patch.enforceOnSleepWake, false)
        XCTAssertEqual(patch.preventSleepDuringActiveOps, false)
    }
}
