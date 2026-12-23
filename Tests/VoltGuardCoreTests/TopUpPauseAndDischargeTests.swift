import Foundation
import XCTest
@testable import VoltGuardCore

final class TopUpPauseAndDischargeTests: XCTestCase {
    private let controller = BatteryController()

    func testTopUpModeAndAutoClear() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            sailingModeEnabled: false,
            topUpActive: true,
            preventSleepDuringActiveOps: true
        )

        let charging = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(charging.mode, .topUp)
        XCTAssertEqual(charging.targetBclm, 100)
        XCTAssertFalse(charging.targetCh0j)
        XCTAssertTrue(charging.preventSleep)
        XCTAssertTrue(charging.updatedConfig.topUpActive)

        let fullOnAC = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, isCharging: false, fullyCharged: true),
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
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 97, externalConnected: false),
            config: config,
            state: charging.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertTrue(paused.updatedConfig.topUpActive)
        XCTAssertFalse(paused.preventSleep)

        for soc in [98, 99] {
            let unplugged = controller.evaluate(
                telemetry: CoreTestSupport.makeTelemetry(uiSoc: soc, externalConnected: false),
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

    func testTopUpAutoRevertsOnACAndReleasesSleepWhenUnplugged() {
        let t0 = CoreTestSupport.baseDate
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            sailingModeEnabled: false,
            topUpActive: true,
            topUpAutoRevertMinutes: 60,
            preventSleepDuringActiveOps: true
        )

        let unplugged = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, externalConnected: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertEqual(unplugged.mode, .topUp)
        XCTAssertFalse(unplugged.preventSleep)

        let full = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS,
            now: t0
        )
        XCTAssertTrue(full.updatedConfig.topUpActive)
        XCTAssertEqual(full.updatedState.topUpReachedFullAt, t0)

        let reverted = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 100, externalConnected: true, fullyCharged: true),
            config: full.updatedConfig,
            state: full.updatedState,
            ch0jCapability: .restrictedByOS,
            now: t0.addingTimeInterval(3600)
        )
        XCTAssertFalse(reverted.updatedConfig.topUpActive)
        XCTAssertEqual(reverted.targetBclm, 77)
        XCTAssertEqual(reverted.mode, .holdingOnAC)
    }

    func testPauseChargingNowHoldsOnWallPower() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            pauseChargingActive: true
        )

        let first = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 62, externalConnected: true, isCharging: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(first.mode, .pausedOnAC)
        XCTAssertEqual(first.targetBclm, 54)
        XCTAssertFalse(first.targetCh0j)
        XCTAssertEqual(first.updatedState.pausedBaselineSoc, 62)

        let second = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 64, externalConnected: true, isCharging: false),
            config: config,
            state: first.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(second.mode, .pausedOnAC)
        XCTAssertEqual(second.targetBclm, 54)
        XCTAssertEqual(second.updatedState.pausedBaselineSoc, 62)
    }

    func testPauseChargingLowersTargetBclmWhilePreservingBaseline() {
        let config = VoltGuardConfig(enabled: true, chargeLimitUI: 80, pauseChargingActive: true)
        let at70 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, externalConnected: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(at70.updatedState.pausedBaselineSoc, 70)

        let at60 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 60, externalConnected: true),
            config: config,
            state: at70.updatedState,
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(at60.updatedState.pausedBaselineSoc, 70)
        XCTAssertEqual(at60.targetBclm, 52) // inhibitBclm(min(60, 70))
    }

    func testForcedDischargeCH0JSupportedVsRestrictedVsSleepSafety() {
        let config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            sailingModeEnabled: false,
            dischargeTargetUI: 50,
            preventSleepDuringActiveOps: true
        )

        let supported = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertEqual(supported.mode, .discharging)
        XCTAssertTrue(supported.targetCh0j)
        XCTAssertEqual(supported.targetBclm, 42)
        XCTAssertTrue(supported.preventSleep)

        let restricted = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(restricted.mode, .dischargingManualNeeded)
        XCTAssertFalse(restricted.targetCh0j)
        XCTAssertEqual(restricted.targetBclm, 67)
        XCTAssertTrue(restricted.statusNote.contains("unplug charger until 50%"))

        let notPresent = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent
        )
        XCTAssertEqual(notPresent.mode, .dischargingManualNeeded)
        XCTAssertFalse(notPresent.targetCh0j)

        let sleeping = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            isSleeping: true
        )
        XCTAssertFalse(sleeping.targetCh0j)
        XCTAssertEqual(sleeping.targetBclm, 77)
        XCTAssertFalse(sleeping.preventSleep)

        var lowTargetConfig = config
        lowTargetConfig.dischargeTargetUI = 5 // clamped to 15
        let atFloor = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, externalConnected: true),
            config: lowTargetConfig,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertFalse(atFloor.targetCh0j)
        XCTAssertNil(atFloor.updatedConfig.dischargeTargetUI)

        let reached = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 50, externalConnected: true, isCharging: false),
            config: config,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported
        )
        XCTAssertNil(reached.updatedConfig.dischargeTargetUI)
        XCTAssertFalse(reached.targetCh0j)
        XCTAssertEqual(reached.targetBclm, 77)
        XCTAssertEqual(reached.mode, .holdingOnAC)
    }

    func testForcedDischargeUnpluggedTracksDischargingModeWithoutCH0J() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            dischargeTargetUI: 45,
            preventSleepDuringActiveOps: true
        )
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 65, externalConnected: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .restrictedByOS
        )
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertFalse(d.targetCh0j)
        XCTAssertTrue(d.preventSleep)
        XCTAssertEqual(d.updatedConfig.dischargeTargetUI, 45)
    }

    func testInvalidBatterySampleGuardDoesNotAdvanceDischargeOrCalibration() {
        let invalidTelemetry = CoreTestSupport.makeTelemetry(
            isSampleValid: false,
            hasSocReading: false,
            uiSoc: 0,
            externalConnected: false
        )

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

    func testModePrecedenceDisabledOverAllOtherStates() {
        let cfg = VoltGuardConfig(
            enabled: false,
            chargeLimitUI: 60,
            topUpActive: true,
            pauseChargingActive: true,
            dischargeTargetUI: 30,
            calibration: CalibrationState(phase: .chargingTo100, phaseStartedAt: CoreTestSupport.baseDate)
        )
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 48.0, externalConnected: true),
            config: cfg,
            state: ControllerRuntimeState(sailingHolding: true, heatPaused: true),
            ch0jCapability: .supported
        )
        XCTAssertEqual(d.mode, .disabled)
        XCTAssertEqual(d.targetBclm, 100)
        XCTAssertFalse(d.targetCh0j)
        XCTAssertFalse(d.preventSleep)
    }
}
