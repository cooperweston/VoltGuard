import Foundation
import XCTest
@testable import VoltGuardCore
@testable import VoltGuardDaemonKit

final class PowerUIAndPollingRegressionTests: XCTestCase {
    private let discreteLimits = [80, 85, 90, 95, 100]

    // MARK: - PowerUI Inhibitory Enforcement

    func testPowerUIHeatProtectionBelowFloorSurfacesHardwareErrorOnTick1AndTick2() throws {
        let smc = SimulatedSMC(
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discreteLimits,
            ch0jCapability: .notPresent,
            adapterKey: nil
        )
        let pui = SimulatedPowerUI(
            probeResult: PowerUIProbeResult(supported: true, availableLimits: discreteLimits),
            limit: 80,
            enabled: true
        )
        let enforcer = HardwareEnforcer(smc: smc, powerUI: pui)
        enforcer.probeInitialHardware(powerWatcherReady: true)

        let controller = BatteryController()
        var config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 80,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 35.0
        )
        var runtimeState = ControllerRuntimeState()
        var telemetry = BatteryTelemetry(
            uiSoc: 70,
            rawSoc: 70,
            temperatureC: 42.0,
            hasTemperatureReading: true,
            temperatureIsFresh: true,
            externalConnected: true,
            isCharging: true
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Tick 1 (forceReapply: true -> write+readback path)
        var decision1 = controller.evaluate(
            telemetry: telemetry,
            config: config,
            state: runtimeState,
            ch0jCapability: enforcer.ch0jCapability,
            backend: enforcer.chargeControlBackend,
            supportedNativeLimits: enforcer.supportedNativeLimits,
            now: t0
        )
        runtimeState = decision1.updatedState
        let err1 = enforcer.enforce(
            decision: &decision1,
            telemetry: &telemetry,
            config: &config,
            runtimeState: &runtimeState,
            controller: controller,
            forceReapply: true,
            reason: "tick1-heat",
            isSleeping: false,
            powerWatcherReady: true,
            evalNow: t0,
            nowNs: 100_000_000_000,
            onConfigChanged: {}
        )
        XCTAssertEqual(pui.limit, 80, "Best-effort 80% cap must still be applied")
        XCTAssertTrue(pui.enabled)
        let unwrappedErr1 = try XCTUnwrap(err1, "Heat Protection below PowerUI floor must NOT report silent success on tick 1")
        XCTAssertTrue(unwrappedErr1.contains("Heat Protection"))
        XCTAssertTrue(unwrappedErr1.contains("80%"))
        XCTAssertEqual(enforcer.lastHardwareError, unwrappedErr1)

        // Tick 2 (forceReapply: false -> PowerUI already at 80%, hits !force && matches early-return path)
        var decision2 = controller.evaluate(
            telemetry: telemetry,
            config: config,
            state: runtimeState,
            ch0jCapability: enforcer.ch0jCapability,
            backend: enforcer.chargeControlBackend,
            supportedNativeLimits: enforcer.supportedNativeLimits,
            now: t0.addingTimeInterval(3)
        )
        runtimeState = decision2.updatedState
        let err2 = enforcer.enforce(
            decision: &decision2,
            telemetry: &telemetry,
            config: &config,
            runtimeState: &runtimeState,
            controller: controller,
            forceReapply: false,
            reason: "tick2-heat",
            isSleeping: false,
            powerWatcherReady: true,
            evalNow: t0.addingTimeInterval(3),
            nowNs: 103_000_000_000,
            onConfigChanged: {}
        )
        let unwrappedErr2 = try XCTUnwrap(err2, "Tick 2 early-return path must preserve PowerUI inhibition hardwareError")
        XCTAssertTrue(unwrappedErr2.contains("Heat Protection"))
        XCTAssertEqual(enforcer.lastHardwareError, unwrappedErr2)
    }

    func testPowerUIHeatProtectionAboveFloorSucceedsWithInhibitoryLimit() {
        let smc = SimulatedSMC(
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discreteLimits,
            ch0jCapability: .notPresent,
            adapterKey: nil
        )
        let pui = SimulatedPowerUI(
            probeResult: PowerUIProbeResult(supported: true, availableLimits: discreteLimits),
            limit: 95,
            enabled: true
        )
        let enforcer = HardwareEnforcer(smc: smc, powerUI: pui)
        enforcer.probeInitialHardware(powerWatcherReady: true)

        let controller = BatteryController()
        var config = VoltGuardConfig(
            enabled: true,
            chargeLimitUI: 95,
            heatProtectionEnabled: true,
            heatProtectionMaxTempC: 40.0,
            heatProtectionResumeTempC: 35.0
        )
        var runtimeState = ControllerRuntimeState()
        var telemetry = BatteryTelemetry(
            uiSoc: 90,
            rawSoc: 90,
            temperatureC: 42.0,
            hasTemperatureReading: true,
            temperatureIsFresh: true,
            externalConnected: true,
            isCharging: true
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var decision = controller.evaluate(
            telemetry: telemetry,
            config: config,
            state: runtimeState,
            ch0jCapability: enforcer.ch0jCapability,
            backend: enforcer.chargeControlBackend,
            supportedNativeLimits: enforcer.supportedNativeLimits,
            now: t0
        )
        runtimeState = decision.updatedState
        let err = enforcer.enforce(
            decision: &decision,
            telemetry: &telemetry,
            config: &config,
            runtimeState: &runtimeState,
            controller: controller,
            forceReapply: false,
            reason: "heat-above-floor",
            isSleeping: false,
            powerWatcherReady: true,
            evalNow: t0,
            nowNs: 100_000_000_000,
            onConfigChanged: {}
        )
        XCTAssertNil(err)
        XCTAssertNil(enforcer.lastHardwareError)
        XCTAssertEqual(pui.limit, 80, "inhibitBclm(90)=82 must choose inhibitoryLimit 80%")
        XCTAssertTrue(pui.enabled)
    }

    func testPowerUIIPCPauseBelowFloorAndStartCalibrationRejectedCleanly() throws {
        let smc = SimulatedSMC(
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discreteLimits,
            ch0jCapability: .notPresent,
            adapterKey: nil
        )
        let pui = SimulatedPowerUI(
            probeResult: PowerUIProbeResult(supported: true, availableLimits: discreteLimits),
            limit: 80,
            enabled: true
        )
        let reader = SimulatedBatteryReader(
            telemetry: BatteryTelemetry(
                uiSoc: 72,
                rawSoc: 72,
                temperatureC: 32.0,
                hasTemperatureReading: true,
                temperatureIsFresh: true,
                externalConnected: true,
                isCharging: true
            )
        )
        let harness = try DaemonTestHarness(smc: smc, powerUI: pui, batteryReader: reader)
        defer { harness.tearDown() }

        // Pause Charging below PowerUI floor (72% < 80%) must be rejected without mutating config
        let pauseResp = try harness.client.send(.setPauseCharging(true))
        XCTAssertFalse(pauseResp.ok)
        XCTAssertEqual(pauseResp.status?.config.pauseChargingActive, false)
        XCTAssertTrue(pauseResp.error?.contains("80%") == true, "Unexpected error: \(String(describing: pauseResp.error))")

        // Start Calibration on PowerUI (minLimit 80% > 15%) must be rejected without activating calibration
        let calResp = try harness.client.send(.startCalibration(holdSeconds: 600))
        XCTAssertFalse(calResp.ok)
        XCTAssertEqual(calResp.status?.config.calibration.isActive, false)
        XCTAssertTrue(calResp.error?.contains("15%") == true, "Unexpected error: \(String(describing: calResp.error))")
        XCTAssertTrue(calResp.error?.contains("80%") == true, "Unexpected error: \(String(describing: calResp.error))")

        // Manual discharge below floor while plugged in on PowerUI without AC cutoff must surface hardwareError (ok == false)
        let disResp = try harness.client.send(.startDischarge(50))
        XCTAssertFalse(disResp.ok)
        let disErr = try XCTUnwrap(disResp.status?.lastHardwareError)
        XCTAssertTrue(disErr.contains("Discharge"))
        XCTAssertTrue(disErr.contains("80%"))
    }

    func testPowerUIPreSeededCalibrationHoldingAt15SurfacesHardwareError() throws {
        let smc = SimulatedSMC(
            backend: .appleSiliconPowerUI,
            supportedNativeLimits: discreteLimits,
            ch0jCapability: .notPresent,
            adapterKey: nil
        )
        let pui = SimulatedPowerUI(
            probeResult: PowerUIProbeResult(supported: true, availableLimits: discreteLimits),
            limit: 80,
            enabled: true
        )
        let reader = SimulatedBatteryReader(
            telemetry: BatteryTelemetry(
                uiSoc: 15,
                rawSoc: 15,
                temperatureC: 30.0,
                hasTemperatureReading: true,
                temperatureIsFresh: true,
                externalConnected: true,
                isCharging: true
            )
        )
        var seededCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 80)
        seededCfg.calibration = CalibrationState(
            phase: .holdingAt15,
            phaseStartedAt: Date(),
            holdDurationSeconds: 600
        )
        let encoded = try VoltGuardCodec.makeEncoder().encode(seededCfg)
        let harness = try DaemonTestHarness(
            smc: smc,
            powerUI: pui,
            batteryReader: reader,
            preSeedConfig: encoded
        )
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        XCTAssertTrue(resp.ok)
        let hwErr = try XCTUnwrap(resp.status?.lastHardwareError)
        XCTAssertTrue(hwErr.contains("15%"), "Expected 15% hold error, got: \(hwErr)")
        XCTAssertTrue(hwErr.contains("80%"), "Expected 80% floor error, got: \(hwErr)")
    }

    // MARK: - Perpetual Polling & Adapter Cutoff Key Threading

    func testAppleSiliconBackendsDoNotPollSMCEveryTickAndAdvanceVerificationWindow() {
        let backends: [ChargeControlBackend] = [
            .appleSiliconCH0B,
            .appleSiliconCHTE,
            .appleSiliconFirmware,
            .appleSiliconPowerUI,
        ]

        for backend in backends {
            let smc = SimulatedSMC(
                backend: backend,
                supportedNativeLimits: backend == .appleSiliconPowerUI ? discreteLimits : [],
                ch0jCapability: .notPresent,
                adapterKey: nil,
                chargingInhibited: false,
                firmwareState: SMCFirmwareLimitState(active: true, lower: 75, upper: 80)
            )
            let pui = SimulatedPowerUI(
                probeResult: PowerUIProbeResult(
                    supported: backend == .appleSiliconPowerUI,
                    availableLimits: backend == .appleSiliconPowerUI ? discreteLimits : []
                ),
                limit: 80,
                enabled: true
            )
            let reader = SimulatedBatteryReader(
                telemetry: BatteryTelemetry(
                    uiSoc: 70,
                    rawSoc: 70,
                    temperatureC: 30.0,
                    hasTemperatureReading: true,
                    temperatureIsFresh: true,
                    externalConnected: true,
                    isCharging: true
                )
            )
            let telemetryService = TelemetryService(reader: reader)
            let enforcer = HardwareEnforcer(smc: smc, powerUI: pui)
            enforcer.probeInitialHardware(powerWatcherReady: true)

            let controller = BatteryController()
            var config = VoltGuardConfig(enabled: true, chargeLimitUI: 80, sailingModeEnabled: true, sailingDifference: 5)
            var runtimeState = ControllerRuntimeState()

            let t0Ns: UInt64 = 100_000_000_000
            let t0Date = Date(timeIntervalSince1970: 1_700_000_000)

            // Initial startup cycle at t0Ns establishes baseline verification timestamp
            var tel0 = telemetryService.readForControlLoop(
                nowNs: t0Ns,
                forceReapply: true,
                forceFullSMC: false,
                reuseCurrentTelemetry: false,
                config: config,
                heatPaused: false,
                smc: smc,
                enforcer: enforcer
            )
            var dec0 = controller.evaluate(
                telemetry: tel0,
                config: config,
                state: runtimeState,
                ch0jCapability: enforcer.ch0jCapability,
                backend: enforcer.chargeControlBackend,
                supportedNativeLimits: enforcer.supportedNativeLimits,
                now: t0Date
            )
            runtimeState = dec0.updatedState
            _ = enforcer.enforce(
                decision: &dec0,
                telemetry: &tel0,
                config: &config,
                runtimeState: &runtimeState,
                controller: controller,
                forceReapply: true,
                reason: "startup",
                isSleeping: false,
                powerWatcherReady: true,
                evalNow: t0Date,
                nowNs: t0Ns,
                onConfigChanged: {}
            )
            XCTAssertEqual(enforcer.lastBclmVerifyNs, t0Ns, "Backend \(backend) must record t0Ns after startup write")

            // Between t0Ns and t0Ns + 60s: MUST NOT set verifyBclm=true, MUST NOT query BCLM or backend hardware
            let beforeSnapCount = smc.snapshotCalls.count
            let beforeInhibitReads = smc.readChargingInhibitedCalls
            let beforeFwReads = smc.readFirmwareCalls
            let beforePuiReads = pui.getLimitCalls

            for step in 1...5 {
                let tickNs = t0Ns + UInt64(step) * 5_000_000_000
                let tickDate = t0Date.addingTimeInterval(Double(step * 5))
                var tel = telemetryService.readForControlLoop(
                    nowNs: tickNs,
                    forceReapply: false,
                    forceFullSMC: false,
                    reuseCurrentTelemetry: false,
                    config: config,
                    heatPaused: false,
                    smc: smc,
                    enforcer: enforcer
                )
                if case .controlLoop(_, _, _, _, _, let verifyBclm, let readBclm) = reader.recordedReads.last?.strategy {
                    XCTAssertFalse(verifyBclm, "Backend \(backend) must not set verifyBclm between 60s intervals")
                    XCTAssertFalse(readBclm, "Backend \(backend) must never set readBclm=true on Apple Silicon")
                } else {
                    XCTFail("Expected .controlLoop strategy")
                }
                var dec = controller.evaluate(
                    telemetry: tel,
                    config: config,
                    state: runtimeState,
                    ch0jCapability: enforcer.ch0jCapability,
                    backend: enforcer.chargeControlBackend,
                    supportedNativeLimits: enforcer.supportedNativeLimits,
                    now: tickDate
                )
                runtimeState = dec.updatedState
                _ = enforcer.enforce(
                    decision: &dec,
                    telemetry: &tel,
                    config: &config,
                    runtimeState: &runtimeState,
                    controller: controller,
                    forceReapply: false,
                    reason: "periodic-\(step)",
                    isSleeping: false,
                    powerWatcherReady: true,
                    evalNow: tickDate,
                    nowNs: tickNs,
                    onConfigChanged: {}
                )
            }

            XCTAssertEqual(smc.snapshotCalls.count, beforeSnapCount, "Backend \(backend) must not query SMC between 60s intervals")
            XCTAssertEqual(smc.readChargingInhibitedCalls, beforeInhibitReads, "Backend \(backend) must not poll charging switch every tick")
            XCTAssertEqual(smc.readFirmwareCalls, beforeFwReads, "Backend \(backend) must not poll firmware keys every tick")
            XCTAssertEqual(pui.getLimitCalls, beforePuiReads, "Backend \(backend) must not poll PowerUI every tick")

            // At t0Ns + 60s: MUST perform ONE live verification readback and update lastBclmVerifyNs / lastHardwareVerifiedAt
            let verifyNs = t0Ns + TelemetryService.bclmVerifyIntervalNs
            let verifyDate = t0Date.addingTimeInterval(60)
            var telV = telemetryService.readForControlLoop(
                nowNs: verifyNs,
                forceReapply: false,
                forceFullSMC: false,
                reuseCurrentTelemetry: false,
                config: config,
                heatPaused: false,
                smc: smc,
                enforcer: enforcer
            )
            var decV = controller.evaluate(
                telemetry: telV,
                config: config,
                state: runtimeState,
                ch0jCapability: enforcer.ch0jCapability,
                backend: enforcer.chargeControlBackend,
                supportedNativeLimits: enforcer.supportedNativeLimits,
                now: verifyDate
            )
            runtimeState = decV.updatedState
            _ = enforcer.enforce(
                decision: &decV,
                telemetry: &telV,
                config: &config,
                runtimeState: &runtimeState,
                controller: controller,
                forceReapply: false,
                reason: "verify-60s",
                isSleeping: false,
                powerWatcherReady: true,
                evalNow: verifyDate,
                nowNs: verifyNs,
                onConfigChanged: {}
            )

            XCTAssertEqual(enforcer.lastBclmVerifyNs, verifyNs, "Backend \(backend) must advance lastBclmVerifyNs on 60s verify")
            XCTAssertEqual(enforcer.lastHardwareVerifiedAt, verifyDate, "Backend \(backend) must advance lastHardwareVerifiedAt on 60s verify")

            let afterVerifyInhibit = smc.readChargingInhibitedCalls
            let afterVerifyFw = smc.readFirmwareCalls
            let afterVerifyPui = pui.getLimitCalls
            switch backend {
            case .appleSiliconCH0B, .appleSiliconCHTE:
                XCTAssertEqual(afterVerifyInhibit, beforeInhibitReads + 1)
            case .appleSiliconFirmware:
                XCTAssertEqual(afterVerifyFw, beforeFwReads + 1)
            case .appleSiliconPowerUI:
                XCTAssertEqual(afterVerifyPui, beforePuiReads + 1)
            default:
                break
            }

            // Next tick (+1s after verify): MUST NOT poll again
            let nextNs = verifyNs + 1_000_000_000
            let nextDate = verifyDate.addingTimeInterval(1)
            var telNext = telemetryService.readForControlLoop(
                nowNs: nextNs,
                forceReapply: false,
                forceFullSMC: false,
                reuseCurrentTelemetry: false,
                config: config,
                heatPaused: false,
                smc: smc,
                enforcer: enforcer
            )
            var decNext = controller.evaluate(
                telemetry: telNext,
                config: config,
                state: runtimeState,
                ch0jCapability: enforcer.ch0jCapability,
                backend: enforcer.chargeControlBackend,
                supportedNativeLimits: enforcer.supportedNativeLimits,
                now: nextDate
            )
            runtimeState = decNext.updatedState
            _ = enforcer.enforce(
                decision: &decNext,
                telemetry: &telNext,
                config: &config,
                runtimeState: &runtimeState,
                controller: controller,
                forceReapply: false,
                reason: "post-verify-1s",
                isSleeping: false,
                powerWatcherReady: true,
                evalNow: nextDate,
                nowNs: nextNs,
                onConfigChanged: {}
            )

            XCTAssertEqual(smc.readChargingInhibitedCalls, afterVerifyInhibit, "Backend \(backend) must not poll +1s after verify")
            XCTAssertEqual(smc.readFirmwareCalls, afterVerifyFw, "Backend \(backend) must not poll +1s after verify")
            XCTAssertEqual(pui.getLimitCalls, afterVerifyPui, "Backend \(backend) must not poll +1s after verify")
        }
    }

    func testTelemetryServiceThreadsAdapterCutoffKeyThroughBatteryReaderToSMC() {
        for cutoffKey in [AdapterCutoffKey.ch0i, .chie] {
            let smc = SimulatedSMC(
                backend: .appleSiliconCHTE,
                ch0jCapability: .supported,
                adapterKey: cutoffKey
            )
            let pui = SimulatedPowerUI()
            let reader = SimulatedBatteryReader()
            let telemetryService = TelemetryService(reader: reader)
            let enforcer = HardwareEnforcer(smc: smc, powerUI: pui)
            enforcer.probeInitialHardware(powerWatcherReady: true)

            _ = telemetryService.readForControlLoop(
                nowNs: 100_000_000_000,
                forceReapply: true,
                forceFullSMC: false,
                reuseCurrentTelemetry: false,
                config: VoltGuardConfig(),
                heatPaused: false,
                smc: smc,
                enforcer: enforcer
            )

            XCTAssertEqual(reader.recordedReads.last?.adapterCutoffKey, cutoffKey)
            XCTAssertEqual(smc.snapshotCalls.last?.adapterCutoffKey, cutoffKey)
            XCTAssertEqual(smc.snapshotCalls.last?.includeCH0J, true)
            XCTAssertEqual(smc.snapshotCalls.last?.includeBCLM, false)

            _ = telemetryService.readFull(nowNs: 105_000_000_000, smc: smc, enforcer: enforcer)
            XCTAssertEqual(reader.recordedReads.last?.adapterCutoffKey, cutoffKey)
            XCTAssertEqual(smc.snapshotCalls.last?.adapterCutoffKey, cutoffKey)
        }
    }
}
