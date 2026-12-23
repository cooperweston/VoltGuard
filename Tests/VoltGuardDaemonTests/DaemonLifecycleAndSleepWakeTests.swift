import Foundation
import XCTest
@testable import VoltGuardCore
@testable import VoltGuardDaemonKit

final class DaemonLifecycleAndSleepWakeTests: XCTestCase {
    func testDetectsAllSixChargeControlBackends() throws {
        let cases: [(ChargeControlBackend, AdapterCutoffKey?, PowerUIProbeResult, [Int])] = [
            (.intelBCLM, .ch0j, PowerUIProbeResult(supported: false), []),
            (.appleSiliconFirmware, .chie, PowerUIProbeResult(supported: false), []),
            (.appleSiliconCHTE, .ch0i, PowerUIProbeResult(supported: false), []),
            (.appleSiliconCH0B, .ch0i, PowerUIProbeResult(supported: false), []),
            (.appleSiliconPowerUI, nil, PowerUIProbeResult(supported: true, availableLimits: [80, 85, 90, 95, 100]), [80, 85, 90, 95, 100]),
            (.unsupported, nil, PowerUIProbeResult(supported: false), []),
        ]

        for (backend, cutoffKey, puiProbe, expectedLimits) in cases {
            let smc = SimulatedSMC(
                backend: backend,
                supportedNativeLimits: expectedLimits,
                ch0jCapability: cutoffKey == nil ? .notPresent : .supported,
                adapterKey: cutoffKey
            )
            let pui = SimulatedPowerUI(probeResult: puiProbe)
            let harness = try DaemonTestHarness(smc: smc, powerUI: pui)
            defer { harness.tearDown() }

            let resp = try harness.client.send(.getStatus)
            XCTAssertTrue(resp.ok)
            XCTAssertEqual(resp.status?.chargeControlBackend, backend)
            XCTAssertEqual(resp.status?.adapterCutoffKey, cutoffKey)
            XCTAssertEqual(resp.status?.supportedNativeLimits, expectedLimits)
        }
    }

    func testBCLMReadbackMismatchSetsLastHardwareError() throws {
        let smc = SimulatedSMC(backend: .intelBCLM, bclm: 50)
        smc.forcedReadbackBCLM = 99
        let harness = try DaemonTestHarness(smc: smc)
        defer { harness.tearDown() }

        let resp = try harness.client.send(.getStatus)
        XCTAssertTrue(resp.ok)
        let err = try XCTUnwrap(resp.status?.lastHardwareError)
        XCTAssertTrue(err.contains("mismatch"), "Expected readback mismatch error, got: \(err)")
    }

    func testCH0BAndCHTENotPrivilegedFallsBackToPowerUI() throws {
        for backend in [ChargeControlBackend.appleSiliconCH0B, .appleSiliconCHTE] {
            let smc = SimulatedSMC(backend: backend, ch0jCapability: .notPresent, adapterKey: nil)
            smc.writeChargingInhibitedError = SMCError.notPrivileged
            let pui = SimulatedPowerUI(
                probeResult: PowerUIProbeResult(supported: true, availableLimits: [80, 85, 90, 95, 100])
            )
            let harness = try DaemonTestHarness(smc: smc, powerUI: pui)
            defer { harness.tearDown() }

            let resp = try harness.client.send(.getStatus)
            XCTAssertTrue(resp.ok)
            XCTAssertEqual(resp.status?.chargeControlBackend, .appleSiliconPowerUI)
            XCTAssertEqual(resp.status?.supportedNativeLimits, [80, 85, 90, 95, 100])
        }
    }

    func testRuntimeCH0JNotPrivilegedDowngradesToRestrictedByOS() throws {
        let smc = SimulatedSMC(backend: .intelBCLM, bclm: 77, ch0jCapability: .supported, adapterKey: .ch0j, adapterCutoff: false)
        smc.writeAdapterCutoffError = SMCError.notPrivileged
        let reader = SimulatedBatteryReader(telemetry: BatteryTelemetry(uiSoc: 75, rawSoc: 72, temperatureC: 30.0, externalConnected: true))
        let harness = try DaemonTestHarness(smc: smc, batteryReader: reader)
        defer { harness.tearDown() }

        let resp = try harness.client.send(.startDischarge(50))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.status?.ch0jCapability, .restrictedByOS)
        XCTAssertEqual(resp.status?.mode, .dischargingManualNeeded)
    }

    func testSleepClearsCH0JAndFlushesWhileWakeReappliesAndPowerSourceReevaluates() throws {
        let smc = SimulatedSMC(backend: .intelBCLM, bclm: 77, ch0jCapability: .supported, adapterKey: .ch0j, adapterCutoff: false)
        let reader = SimulatedBatteryReader(telemetry: BatteryTelemetry(uiSoc: 75, rawSoc: 72, temperatureC: 30.0, externalConnected: true))
        let harness = try DaemonTestHarness(smc: smc, batteryReader: reader)
        defer { harness.tearDown() }

        let start = try harness.client.send(.startDischarge(50))
        XCTAssertTrue(start.ok)
        XCTAssertTrue(smc.adapterCutoff)
        XCTAssertEqual(start.status?.mode, .discharging)

        // Trigger sleep: must clear CH0J and flush config synchronously to disk.
        harness.watcher?.onWillSleep()
        XCTAssertFalse(smc.adapterCutoff, "Sleep callback must clear active CH0J cutoff")
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.configPath))

        // Wake re-applies hardware control and resumes evaluation.
        let beforeReads = reader.readCount
        harness.watcher?.onWake()
        XCTAssertGreaterThan(reader.readCount, beforeReads)
        let afterWake = try harness.client.send(.getStatus)
        XCTAssertEqual(afterWake.status?.mode, .discharging)
        XCTAssertTrue(smc.adapterCutoff)

        // Power source change triggers immediate async re-evaluation.
        reader.setTelemetry(BatteryTelemetry(uiSoc: 74, rawSoc: 71, temperatureC: 30.0, externalConnected: false))
        harness.watcher?.onPowerSourceChanged()
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if let status = try harness.client.send(.getStatus).status, !status.telemetry.externalConnected {
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let afterUnplug = try harness.client.send(.getStatus)
        XCTAssertEqual(afterUnplug.status?.telemetry.externalConnected, false)
        XCTAssertFalse(smc.adapterCutoff)
    }

    func testPowerWatcherStartFailureDisablesAutomaticCH0J() throws {
        let smc = SimulatedSMC(backend: .intelBCLM, ch0jCapability: .supported, adapterKey: .ch0j, adapterCutoff: false)
        let harness = try DaemonTestHarness(smc: smc, watcherStartSucceeds: false)
        defer { harness.tearDown() }

        let status = try harness.client.send(.getStatus).status
        XCTAssertEqual(status?.ch0jCapability, .restrictedByOS)

        let dis = try harness.client.send(.startDischarge(50))
        XCTAssertTrue(dis.ok)
        XCTAssertFalse(smc.adapterCutoff)
        XCTAssertEqual(dis.status?.mode, .dischargingManualNeeded)
    }

    func testShutdownClearsCH0JBeforeStoppingPowerWatcher() throws {
        let log = EventRecorder()
        let smc = SimulatedSMC(backend: .intelBCLM, bclm: 77, ch0jCapability: .supported, adapterKey: .ch0j, adapterCutoff: false, eventLog: log)
        let reader = SimulatedBatteryReader(telemetry: BatteryTelemetry(uiSoc: 75, rawSoc: 72, temperatureC: 30.0, externalConnected: true))
        let harness = try DaemonTestHarness(smc: smc, batteryReader: reader, eventLog: log)

        let dis = try harness.client.send(.startDischarge(50))
        XCTAssertTrue(dis.ok)
        XCTAssertTrue(smc.adapterCutoff)

        harness.daemon.shutdown(reason: "unit-test")
        try? FileManager.default.removeItem(atPath: harness.socketPath)
        try? FileManager.default.removeItem(at: harness.tempDir)

        let events = log.snapshot()
        let clearIndex = events.lastIndex(of: "smc.writeAdapterCutoff(false, CH0J)")
        let stopIndex = events.lastIndex(of: "powerWatcher.stop")
        XCTAssertNotNil(clearIndex, "Expected shutdown to clear CH0J, events: \(events)")
        XCTAssertNotNil(stopIndex, "Expected shutdown to stop PowerWatcher, events: \(events)")
        if let clearIndex, let stopIndex {
            XCTAssertLessThan(clearIndex, stopIndex, "CH0J must be cleared BEFORE PowerWatcher stops")
        }
    }
}
