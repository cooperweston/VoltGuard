import Foundation
import XCTest
@testable import VoltGuardCore

final class CalibrationTests: XCTestCase {
    private let controller = BatteryController()

    func testCalibrationSixPhaseProgressionAndCompletion() {
        let t0 = CoreTestSupport.baseDate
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

        let s1a = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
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

        let t1 = t0.addingTimeInterval(300)
        let s1b = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s1a.updatedConfig,
            state: s1a.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t1
        )
        XCTAssertEqual(s1b.updatedConfig.calibration.phase, .holdingAt100First)
        XCTAssertEqual(s1b.targetBclm, 100)
        XCTAssertTrue(s1b.preventSleep)

        let t2 = t1.addingTimeInterval(600)
        let s2 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s1b.updatedConfig,
            state: s1b.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t2
        )
        XCTAssertEqual(s2.updatedConfig.calibration.phase, .dischargingTo15)
        XCTAssertTrue(s2.updatedConfig.calibration.needsManualUnplug)
        XCTAssertEqual(s2.targetBclm, 10)
        XCTAssertFalse(s2.targetCh0j)

        let s3a = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 50, externalConnected: false),
            config: s2.updatedConfig,
            state: s2.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t2.addingTimeInterval(60)
        )
        XCTAssertEqual(s3a.updatedConfig.calibration.phase, .dischargingTo15)
        XCTAssertFalse(s3a.updatedConfig.calibration.needsManualUnplug)
        XCTAssertEqual(s3a.targetBclm, 10)

        let t3 = t2.addingTimeInterval(3000)
        let s3b = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, externalConnected: true),
            config: s3a.updatedConfig,
            state: s3a.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t3
        )
        XCTAssertEqual(s3b.updatedConfig.calibration.phase, .holdingAt15)
        XCTAssertFalse(s3b.targetCh0j)
        XCTAssertEqual(s3b.targetBclm, 10)

        let t4 = t3.addingTimeInterval(600)
        let s4 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, externalConnected: true),
            config: s3b.updatedConfig,
            state: s3b.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t4
        )
        XCTAssertEqual(s4.updatedConfig.calibration.phase, .rechargingTo100)
        XCTAssertEqual(s4.targetBclm, 100)
        XCTAssertFalse(s4.targetCh0j)

        let t5 = t4.addingTimeInterval(3600)
        let s5 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: s4.updatedConfig,
            state: s4.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t5
        )
        XCTAssertEqual(s5.updatedConfig.calibration.phase, .holdingAt100Final)
        XCTAssertEqual(s5.targetBclm, 100)

        let t6 = t5.addingTimeInterval(600)
        config = s5.updatedConfig
        state = s5.updatedState
        let s6 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, isCharging: false, fullyCharged: true),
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

    func testCalibrationCutoffRequiresValidSampleAndExternalPower() {
        let config = VoltGuardConfig(calibration: CalibrationState(phase: .dischargingTo15))
        let sample = CoreTestSupport.makeTelemetry(uiSoc: 50)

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

        XCTAssertFalse(evaluate(CoreTestSupport.makeTelemetry(uiSoc: 50, externalConnected: false)).targetCh0j)
        let atFloor = evaluate(CoreTestSupport.makeTelemetry(uiSoc: 15))
        XCTAssertFalse(atFloor.targetCh0j)
        XCTAssertEqual(atFloor.updatedConfig.calibration.phase, .holdingAt15)
    }

    func testCalibrationUnpluggedNeedsManualPlugInAndEmergencyAbort() {
        let t0 = CoreTestSupport.baseDate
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

        let unplugged = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 9, externalConnected: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(900)
        )
        XCTAssertEqual(unplugged.updatedConfig.calibration.phase, .holdingAt15)
        XCTAssertTrue(unplugged.updatedConfig.calibration.needsManualPlugIn)
        XCTAssertFalse(unplugged.preventSleep)

        let abortTime = t0.addingTimeInterval(1200)
        for soc in [8, 7] {
            let critical = controller.evaluate(
                telemetry: CoreTestSupport.makeTelemetry(uiSoc: soc, externalConnected: false),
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

        var allowSleepCfg = config
        allowSleepCfg.preventSleepDuringActiveOps = false
        let onAC = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, externalConnected: true),
            config: allowSleepCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(100)
        )
        XCTAssertFalse(onAC.preventSleep)
    }

    func testSleepDuringCalibrationLowPhasePreservesInhibition() {
        let t0 = CoreTestSupport.baseDate
        for phase in [CalibrationPhase.dischargingTo15, CalibrationPhase.holdingAt15] {
            let cfg = VoltGuardConfig(
                enabled: true,
                chargeLimitUI: 80,
                calibration: CalibrationState(phase: phase, phaseStartedAt: t0, holdDurationSeconds: 1800)
            )
            let decision = controller.evaluate(
                telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, externalConnected: true),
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
        let t0 = CoreTestSupport.baseDate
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

        let d1 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(200)
        )
        cfg = d1.updatedConfig
        state = d1.updatedState
        XCTAssertEqual(cfg.calibration.phase, .holdingAt100Final)
        XCTAssertEqual(cfg.calibration.holdAccumulatedSeconds, 200, accuracy: 0.5)

        let d2 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 92, externalConnected: false),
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

        let d3 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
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

        let d4 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: state,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(1700)
        )
        XCTAssertFalse(d4.updatedConfig.calibration.isActive)
        XCTAssertEqual(d4.updatedState.lastCalibrationOutcome, .completed)
        XCTAssertNotNil(d4.updatedState.lastCalibrationEndedAt)
    }

    func testCalibrationZeroHoldDurationAdvancesImmediatelyOnThresholds() {
        let t0 = CoreTestSupport.baseDate
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            calibration: CalibrationState(
                phase: .holdingAt100First,
                phaseStartedAt: t0,
                holdDurationSeconds: 0,
                holdAccumulatedSeconds: 0,
                lastHoldTickAt: t0
            )
        )
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            now: t0
        )
        XCTAssertEqual(d.updatedConfig.calibration.phase, .dischargingTo15)
    }

    func testCalibrationChargingTo100FlagsManualPlugInWhenUnplugged() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            calibration: CalibrationState(phase: .chargingTo100, phaseStartedAt: CoreTestSupport.baseDate)
        )
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 65, externalConnected: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(d.updatedConfig.calibration.needsManualPlugIn)
        XCTAssertFalse(d.preventSleep)
        XCTAssertEqual(d.mode, .calibrating)
    }
}
