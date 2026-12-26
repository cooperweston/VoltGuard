import Foundation
import XCTest
@testable import VoltGuardCore

final class AppleSiliconBackendTests: XCTestCase {
    private let controller = BatteryController()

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

    func testChargeControlBackendPropertyMatrix() {
        XCTAssertTrue(ChargeControlBackend.intelBCLM.isIntelBCLM)
        XCTAssertTrue(ChargeControlBackend.intelBCLM.usesHardwareOffset)
        XCTAssertFalse(ChargeControlBackend.intelBCLM.usesSoftwareChargingSwitch)
        XCTAssertTrue(ChargeControlBackend.intelBCLM.enforcesDuringSleep)
        XCTAssertTrue(ChargeControlBackend.intelBCLM.supportsSailingWindow)

        for sw in [ChargeControlBackend.appleSiliconCHTE, .appleSiliconCH0B] {
            XCTAssertFalse(sw.isIntelBCLM)
            XCTAssertFalse(sw.usesHardwareOffset)
            XCTAssertTrue(sw.usesSoftwareChargingSwitch)
            XCTAssertFalse(sw.enforcesDuringSleep)
            XCTAssertTrue(sw.supportsSailingWindow)
        }

        XCTAssertTrue(ChargeControlBackend.appleSiliconFirmware.enforcesDuringSleep)
        XCTAssertTrue(ChargeControlBackend.appleSiliconFirmware.supportsSailingWindow)
        XCTAssertTrue(ChargeControlBackend.appleSiliconPowerUI.enforcesDuringSleep)
        XCTAssertFalse(ChargeControlBackend.appleSiliconPowerUI.supportsSailingWindow)
        XCTAssertFalse(ChargeControlBackend.unsupported.supportsSailingWindow)
        XCTAssertFalse(ChargeControlBackend.unsupported.enforcesDuringSleep)
    }

    func testAppleSiliconBackendsOffsetSailingSleepFirmwareAndPowerUI() {
        let cfg = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            hardwareOffset: 3,
            sailingModeEnabled: true,
            sailingDifference: 5,
            enforceOnSleepWake: true
        )

        let ch0bCharge = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCH0B
        )
        XCTAssertEqual(ch0bCharge.targetBclm, 80)
        XCTAssertTrue(ch0bCharge.targetChargingEnabled)
        XCTAssertTrue(ch0bCharge.statusNote.contains("CH0B"))

        let chteHit = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, isCharging: false),
            config: cfg,
            state: ch0bCharge.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(chteHit.updatedState.sailingHolding)
        XCTAssertFalse(chteHit.targetChargingEnabled)
        XCTAssertEqual(chteHit.targetBclm, 75)

        let chteHold = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 77, isCharging: false),
            config: cfg,
            state: chteHit.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(chteHold.updatedState.sailingHolding)
        XCTAssertFalse(chteHold.targetChargingEnabled)

        let chteResume = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, isCharging: true),
            config: cfg,
            state: chteHold.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(chteResume.updatedState.sailingHolding)
        XCTAssertTrue(chteResume.targetChargingEnabled)

        var dischargeCfg = cfg
        dischargeCfg.dischargeTargetUI = 50
        let chteSleep = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 65, externalConnected: true, isCharging: true),
            config: dischargeCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE,
            isSleeping: true
        )
        XCTAssertFalse(chteSleep.targetChargingEnabled)
        XCTAssertFalse(chteSleep.targetCh0j)

        let fwActive = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 76, externalConnected: true, isCharging: true),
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
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 76, externalConnected: true),
            config: offCfg,
            state: fwActive.updatedState,
            ch0jCapability: .supported,
            backend: .appleSiliconFirmware
        )
        XCTAssertFalse(fwOff.targetFirmwareActive)
        XCTAssertTrue(fwOff.targetChargingEnabled)

        let pui = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 80, externalConnected: true, isCharging: false),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI
        )
        XCTAssertFalse(pui.updatedState.sailingHolding)
        XCTAssertTrue(pui.targetFirmwareActive)
        XCTAssertEqual(pui.targetFirmwareUpper, 80)

        let heat = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 42.0, externalConnected: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(heat.targetChargingEnabled)
        XCTAssertEqual(heat.mode, .heatProtected)

        var pauseCfg = cfg; pauseCfg.pauseChargingActive = true
        let paused = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 65, externalConnected: true),
            config: pauseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertFalse(paused.targetChargingEnabled)
        XCTAssertEqual(paused.mode, .pausedOnAC)

        var topUpCfg = cfg; topUpCfg.topUpActive = true
        let topUp = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 85, externalConnected: true, isCharging: true),
            config: topUpCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .supported,
            backend: .appleSiliconCHTE
        )
        XCTAssertTrue(topUp.targetChargingEnabled)
        XCTAssertFalse(topUp.targetFirmwareActive)
        XCTAssertEqual(topUp.mode, .topUp)

        let dis = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true),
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
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 60, externalConnected: true),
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

    func testUnsupportedBackendDoesNotClaimActiveChargingControl() {
        let cfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, sailingModeEnabled: true, sailingDifference: 10)
        let d = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 75, externalConnected: true, isCharging: true),
            config: cfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .unsupported
        )
        XCTAssertFalse(d.targetCh0j)
        XCTAssertFalse(d.updatedState.sailingHolding)
    }

    func testPowerUIInhibitoryLimitNeverSnapsUpward() {
        let discrete = [80, 85, 90, 95, 100]
        // Below floor: falls back to lowest available limit (80)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(62, available: discrete), 80)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(15, available: discrete), 80)
        // Between limits: picks highest available <= requested (never snaps upward like snapLimit(83) -> 85)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(83, available: discrete), 80)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(84, available: discrete), 80)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(89, available: discrete), 85)
        // Exact matches
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(80, available: discrete), 80)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(85, available: discrete), 85)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(100, available: discrete), 100)
        // Empty available list: returns clamped requested value
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(72, available: []), 72)
        XCTAssertEqual(PowerUIClient.inhibitoryLimit(5, available: []), 10)
    }

    func testPowerUIHonestStatusNotesForHeatPauseAndCalibrationHold15() {
        let discrete = [80, 85, 90, 95, 100]
        let baseCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80, heatProtectionEnabled: true, heatProtectionMaxTempC: 40, heatProtectionResumeTempC: 35)

        // Heat protection below PowerUI floor (70% < 80%) must NOT falsely claim charging is paused
        let heatBelow = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 70, temperatureC: 42.0, externalConnected: true, isCharging: true),
            config: baseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discrete
        )
        XCTAssertEqual(heatBelow.mode, .heatProtected)
        XCTAssertTrue(heatBelow.statusNote.contains("cannot pause charging below 80%"), "Unexpected note: \(heatBelow.statusNote)")

        // Heat protection above PowerUI floor (90% >= 80%) can pause charging normally
        let heatAbove = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 90, temperatureC: 42.0, externalConnected: true, isCharging: true),
            config: baseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discrete
        )
        XCTAssertEqual(heatAbove.mode, .heatProtected)
        XCTAssertTrue(heatAbove.statusNote.contains("charging paused"), "Unexpected note: \(heatAbove.statusNote)")

        // Pause Charging below PowerUI floor (72% < 80%) must NOT claim charging is paused
        var pauseCfg = baseCfg
        pauseCfg.pauseChargingActive = true
        let pauseBelow = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 72, temperatureC: 30.0, externalConnected: true, isCharging: true),
            config: pauseCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discrete
        )
        XCTAssertEqual(pauseBelow.mode, .pausedOnAC)
        XCTAssertTrue(pauseBelow.statusNote.contains("cannot pause charging below 80%"), "Unexpected note: \(pauseBelow.statusNote)")

        // Calibration holdingAt15 on PowerUI (minLimit 80 > 15) must report inability to hold at 15%
        var calCfg = baseCfg
        calCfg.calibration = CalibrationState(
            phase: .holdingAt15,
            phaseStartedAt: CoreTestSupport.baseDate,
            holdDurationSeconds: 600
        )
        let calHold15 = controller.evaluate(
            telemetry: CoreTestSupport.makeTelemetry(uiSoc: 15, temperatureC: 30.0, externalConnected: true, isCharging: false),
            config: calCfg,
            state: ControllerRuntimeState(),
            ch0jCapability: .notPresent,
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discrete,
            now: CoreTestSupport.baseDate.addingTimeInterval(30)
        )
        XCTAssertEqual(calHold15.mode, .calibrating)
        XCTAssertTrue(calHold15.statusNote.contains("cannot hold at 15%"), "Unexpected note: \(calHold15.statusNote)")
        XCTAssertTrue(calHold15.statusNote.contains("80%"), "Unexpected note: \(calHold15.statusNote)")
    }
}
