import Foundation
import XCTest
@testable import VoltGuardCore
@testable import VoltGuardDaemonKit

final class EndToEndIPCTests: XCTestCase {
    func testAllIPCCommandsOverRealUnixSocketAndKeepAliveConnection() throws {
        let harness = try DaemonTestHarness()
        defer { harness.tearDown() }

        let conn = VoltGuardIPCConnection(socketPath: harness.socketPath)
        defer { conn.closeConnection() }

        let sched = ChargeSchedule(
            id: UUID(),
            name: "Weekday 75%",
            enabled: true,
            weekdays: [2, 3, 4, 5, 6],
            hour: 8,
            minute: 0,
            action: .setLimit,
            limitValue: 75
        )

        XCTAssertTrue(try harness.client.send(.getStatus).ok)
        XCTAssertTrue(try conn.send(.getMenuBarStatus).ok)
        XCTAssertTrue(try conn.send(.getMenuBarPowerStatus).ok)

        let updatedCfg = VoltGuardConfig(enabled: true, chargeLimitUI: 85, hardwareOffset: 2)
        let upd = try conn.send(.updateConfig(updatedCfg))
        XCTAssertTrue(upd.ok)
        XCTAssertEqual(upd.status?.config.chargeLimitUI, 85)
        let rev = try XCTUnwrap(upd.status?.configRevision)

        let patched = try conn.send(.patchConfig(ConfigPatch(expectedRevision: rev, sailingModeEnabled: true, sailingLowerBoundUI: 70)))
        XCTAssertTrue(patched.ok)
        XCTAssertEqual(patched.status?.config.sailingModeEnabled, true)
        XCTAssertEqual(patched.status?.config.sailingLowerBoundUI, 70)

        let upserted = try conn.send(.upsertSchedule(sched))
        XCTAssertTrue(upserted.ok)
        XCTAssertEqual(upserted.status?.config.schedules.count, 1)

        let toggled = try conn.send(.toggleSchedule(id: sched.id, enabled: false))
        XCTAssertTrue(toggled.ok)
        XCTAssertEqual(toggled.status?.config.schedules.first?.enabled, false)

        let deleted = try conn.send(.deleteSchedule(id: sched.id))
        XCTAssertTrue(deleted.ok)
        XCTAssertEqual(deleted.status?.config.schedules.count, 0)

        let lim = try conn.send(.setChargeLimit(80))
        XCTAssertTrue(lim.ok)
        XCTAssertEqual(lim.status?.config.chargeLimitUI, 80)

        let topOn = try conn.send(.setTopUp(true))
        XCTAssertTrue(topOn.ok)
        XCTAssertEqual(topOn.status?.config.topUpActive, true)
        let topOff = try conn.send(.setTopUp(false))
        XCTAssertTrue(topOff.ok)
        XCTAssertEqual(topOff.status?.config.topUpActive, false)

        let pauseOn = try conn.send(.setPauseCharging(true))
        XCTAssertTrue(pauseOn.ok)
        XCTAssertEqual(pauseOn.status?.config.pauseChargingActive, true)
        let pauseOff = try conn.send(.setPauseCharging(false))
        XCTAssertTrue(pauseOff.ok)
        XCTAssertEqual(pauseOff.status?.config.pauseChargingActive, false)

        let disStart = try conn.send(.startDischarge(50))
        XCTAssertTrue(disStart.ok)
        XCTAssertEqual(disStart.status?.config.dischargeTargetUI, 50)
        let disStop = try conn.send(.stopDischarge)
        XCTAssertTrue(disStop.ok)
        XCTAssertNil(disStop.status?.config.dischargeTargetUI)

        let calStart = try conn.send(.startCalibration(holdSeconds: 900))
        XCTAssertTrue(calStart.ok)
        XCTAssertTrue(calStart.status?.config.calibration.isActive == true)
        let calStop = try conn.send(.stopCalibration)
        XCTAssertTrue(calStop.ok)
        XCTAssertTrue(calStop.status?.config.calibration.isActive == false)

        let probe = try conn.send(.probeHardware)
        XCTAssertTrue(probe.ok)
        XCTAssertTrue(probe.message?.contains("Hardware Probe") == true)

        let reset = try conn.send(.resetToDefaults)
        XCTAssertTrue(reset.ok)
        XCTAssertEqual(reset.status?.config.enabled, false)
    }

    func testPatchConfigRejectsStaleExpectedRevision() throws {
        let harness = try DaemonTestHarness()
        defer { harness.tearDown() }

        let conflict = try harness.client.send(.patchConfig(ConfigPatch(expectedRevision: 9999, chargeLimitUI: 60)))
        XCTAssertFalse(conflict.ok)
        XCTAssertTrue(conflict.error?.contains("revision") == true)
    }

    func testAuthorizeMutationRejectsWritesWhileAllowingReads() throws {
        let harness = try DaemonTestHarness(authorizeMutation: { _, _ in false })
        defer { harness.tearDown() }

        XCTAssertTrue(try harness.client.send(.getStatus).ok)
        XCTAssertTrue(try harness.client.send(.getMenuBarStatus).ok)
        XCTAssertTrue(try harness.client.send(.getMenuBarPowerStatus).ok)

        let denied = try harness.client.send(.setChargeLimit(60))
        XCTAssertFalse(denied.ok)
        XCTAssertEqual(denied.status, nil)
        XCTAssertNotNil(denied.error)

        let after = try harness.client.send(.getStatus)
        XCTAssertEqual(after.status?.config.chargeLimitUI, 80)
    }

    func testMalformedAndOversizedFramesDoNotBreakSubsequentRequests() throws {
        let harness = try DaemonTestHarness()
        defer { harness.tearDown() }

        try sendRaw(Data("{bad json\n".utf8), to: harness.socketPath, expectReply: true)
        try sendRaw(Data(repeating: 0x41, count: 270 * 1024) + Data("\n".utf8), to: harness.socketPath, expectReply: false)

        let followUp = try harness.client.send(.getStatus)
        XCTAssertTrue(followUp.ok)
    }

    func testKeepAliveReconnectsAfterCloseAndMeetsLatencyBound() throws {
        let harness = try DaemonTestHarness()
        defer { harness.tearDown() }

        let conn = VoltGuardIPCConnection(socketPath: harness.socketPath)
        defer { conn.closeConnection() }

        XCTAssertTrue(try conn.send(.getStatus).ok)
        conn.closeConnection()
        XCTAssertTrue(try conn.send(.getStatus).ok)

        // Warmup
        for _ in 0..<20 {
            _ = try conn.send(.getStatus)
        }

        let iterations = 500
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            let resp = try conn.send(.getStatus)
            XCTAssertTrue(resp.ok)
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let meanMs = elapsedMs / Double(iterations)
        XCTAssertLessThan(meanMs, 5.0, "Keep-alive IPC round-trip mean (\(meanMs) ms) exceeded 5 ms bound")
    }

    private func sendRaw(_ data: Data, to socketPath: String, expectReply: Bool) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for i in 0..<bytes.count { dest[i] = bytes[i] }
            }
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(rc, 0)

        var written = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n <= 0 { break }
                written += n
            }
        }

        if expectReply {
            var buf = [UInt8](repeating: 0, count: 1024)
            let n = Darwin.read(fd, &buf, buf.count)
            XCTAssertGreaterThan(n, 0)
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            XCTAssertTrue(text.contains("\"ok\":false"))
        }
    }
}
