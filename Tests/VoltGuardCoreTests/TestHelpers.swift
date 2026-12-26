import Foundation
@testable import VoltGuardCore

enum CoreTestSupport {
    static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    static func makeTelemetry(
        timestamp: Date = baseDate,
        isSampleValid: Bool = true,
        hasSocReading: Bool = true,
        uiSoc: Int = 80,
        rawSoc: Int? = nil,
        temperatureC: Double = 32.0,
        hasTemperatureReading: Bool = true,
        temperatureIsFresh: Bool = true,
        externalConnected: Bool = true,
        isCharging: Bool = false,
        fullyCharged: Bool = false,
        voltageMv: Int = 12_000,
        amperageMa: Int = 0,
        smcBclm: Int? = nil,
        smcCh0j: Int? = nil,
        smcBclmFresh: Bool = false,
        smcCh0jFresh: Bool = false
    ) -> BatteryTelemetry {
        BatteryTelemetry(
            timestamp: timestamp,
            isSampleValid: isSampleValid,
            hasSocReading: hasSocReading,
            uiSoc: uiSoc,
            rawSoc: rawSoc ?? max(0, uiSoc - 3),
            voltageMv: voltageMv,
            amperageMa: amperageMa,
            temperatureC: temperatureC,
            hasTemperatureReading: hasTemperatureReading,
            temperatureIsFresh: temperatureIsFresh,
            externalConnected: externalConnected,
            isCharging: isCharging,
            fullyCharged: fullyCharged,
            smcBclm: smcBclm,
            smcCh0j: smcCh0j,
            smcBclmFresh: smcBclmFresh,
            smcCh0jFresh: smcCh0jFresh
        )
    }

    static func makeSampleSchedule(
        id: UUID = UUID(),
        name: String = "Morning \"Top Up\" \\ Test",
        enabled: Bool = true,
        weekdays: [Int] = [2, 3, 4, 5, 6],
        hour: Int = 7,
        minute: Int = 45,
        action: ScheduleAction = .setLimit,
        limitValue: Int? = 85,
        holdDurationSeconds: Int? = nil
    ) -> ChargeSchedule {
        ChargeSchedule(
            id: id,
            name: name,
            enabled: enabled,
            weekdays: weekdays,
            hour: hour,
            minute: minute,
            action: action,
            limitValue: limitValue,
            holdDurationSeconds: holdDurationSeconds
        )
    }
}

final class MockPowerUIClient: PowerUIControlling, @unchecked Sendable {
    private let lock = NSLock()
    var probeResult: PowerUIProbeResult
    var limit: Int
    var enabled: Bool
    var setLimitError: Error?
    var disableError: Error?
    var getLimitError: Error?
    private(set) var recordedSetLimits: [Int] = []
    private(set) var disableCallCount = 0

    init(
        probeResult: PowerUIProbeResult = PowerUIProbeResult(supported: false),
        limit: Int = 100,
        enabled: Bool = false
    ) {
        self.probeResult = probeResult
        self.limit = limit
        self.enabled = enabled
    }

    func probe() -> PowerUIProbeResult {
        lock.lock()
        defer { lock.unlock() }
        return probeResult
    }

    func getLimit() throws -> (limit: Int, enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if let getLimitError { throw getLimitError }
        return (limit: limit, enabled: enabled)
    }

    func setLimit(_ limit: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        recordedSetLimits.append(limit)
        if let setLimitError { throw setLimitError }
        self.limit = limit
        self.enabled = limit < 100
    }

    func disable() throws {
        lock.lock()
        defer { lock.unlock() }
        disableCallCount += 1
        if let disableError { throw disableError }
        self.limit = 100
        self.enabled = false
    }
}

final class MockSMCClient: SMCControlling, @unchecked Sendable {
    private let lock = NSLock()
    var backend: ChargeControlBackend
    var supportedNativeLimits: [Int]
    var bclm: UInt8
    var ch0jCapability: CH0JCapability
    var adapterKey: AdapterCutoffKey?
    var adapterCutoff: Bool
    var chargingInhibited: Bool
    var firmwareState: SMCFirmwareLimitState
    var bclmWriteError: Error?
    var cutoffWriteError: Error?
    private(set) var bclmWrites: [UInt8] = []
    private(set) var cutoffWrites: [Bool] = []
    private(set) var chargingInhibitedWrites: [Bool] = []
    private(set) var firmwareWrites: [SMCFirmwareLimitState] = []
    private(set) var lastSnapshotAdapterCutoffKey: AdapterCutoffKey? = nil

    init(
        backend: ChargeControlBackend = .intelBCLM,
        supportedNativeLimits: [Int] = [],
        bclm: UInt8 = 77,
        ch0jCapability: CH0JCapability = .restrictedByOS,
        adapterKey: AdapterCutoffKey? = .ch0j,
        adapterCutoff: Bool = false,
        chargingInhibited: Bool = false,
        firmwareState: SMCFirmwareLimitState = SMCFirmwareLimitState(active: false, lower: 75, upper: 80)
    ) {
        self.backend = backend
        self.supportedNativeLimits = supportedNativeLimits
        self.bclm = bclm
        self.ch0jCapability = ch0jCapability
        self.adapterKey = adapterKey
        self.adapterCutoff = adapterCutoff
        self.chargingInhibited = chargingInhibited
        self.firmwareState = firmwareState
    }

    func readBCLM() throws -> UInt8 {
        lock.lock(); defer { lock.unlock() }
        return bclm
    }

    func writeBCLM(_ value: UInt8) throws {
        lock.lock(); defer { lock.unlock() }
        bclmWrites.append(value)
        if let bclmWriteError { throw bclmWriteError }
        bclm = max(10, min(100, value))
    }

    func probeCH0J() -> CH0JCapability {
        lock.lock(); defer { lock.unlock() }
        return ch0jCapability
    }

    func readCH0J() throws -> UInt8 {
        lock.lock(); defer { lock.unlock() }
        if ch0jCapability == .notPresent { throw SMCError.keyNotFound("CH0J") }
        return adapterCutoff ? 1 : 0
    }

    func writeCH0J(_ enabled: Bool) throws {
        try writeAdapterCutoff(enabled, key: .ch0j)
    }

    func detectChargeControlBackend(powerUI: (any PowerUIControlling)?) -> (backend: ChargeControlBackend, supportedNativeLimits: [Int]) {
        lock.lock(); defer { lock.unlock() }
        return (backend, supportedNativeLimits)
    }

    func probeAdapterCutoff(backend: ChargeControlBackend) -> (capability: CH0JCapability, key: AdapterCutoffKey?) {
        lock.lock(); defer { lock.unlock() }
        return (ch0jCapability, adapterKey)
    }

    func readAdapterCutoff(key: AdapterCutoffKey) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if ch0jCapability == .notPresent { throw SMCError.keyNotFound(key.rawValue) }
        return adapterCutoff
    }

    func writeAdapterCutoff(_ inhibited: Bool, key: AdapterCutoffKey) throws {
        lock.lock(); defer { lock.unlock() }
        cutoffWrites.append(inhibited)
        if let cutoffWriteError { throw cutoffWriteError }
        adapterCutoff = inhibited
    }

    func readChargingInhibited(backend: ChargeControlBackend) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        return chargingInhibited
    }

    func writeChargingInhibited(_ inhibited: Bool, backend: ChargeControlBackend) throws {
        lock.lock(); defer { lock.unlock() }
        chargingInhibitedWrites.append(inhibited)
        chargingInhibited = inhibited
    }

    func readFirmwareChargeLimit() throws -> SMCFirmwareLimitState {
        lock.lock(); defer { lock.unlock() }
        return firmwareState
    }

    func writeFirmwareChargeLimit(active: Bool, lower: UInt8, upper: UInt8) throws {
        lock.lock(); defer { lock.unlock() }
        let state = SMCFirmwareLimitState(active: active, lower: lower, upper: upper)
        firmwareWrites.append(state)
        firmwareState = state
    }

    func resetToAppleDefaults(ch0jCapability: CH0JCapability) -> SMCClient.HardwareResetResult {
        lock.lock(); defer { lock.unlock() }
        bclm = 100
        adapterCutoff = false
        return SMCClient.HardwareResetResult(bclmApplied: true, ch0jCleared: true, ch0jStatus: .verifiedZero)
    }

    func readThermistors() -> [String: Double] { [:] }
    func readPowerMetrics() -> (systemW: Double?, adapterW: Double?, batteryW: Double?) { (nil, nil, nil) }
    func readCellVoltages() -> [Int] { [] }

    func readTelemetrySnapshot(
        includePower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool
    ) -> SMCTelemetrySnapshot {
        readTelemetrySnapshot(
            includeSystemPower: includePower,
            includeAdapterPower: includePower,
            includeBatteryPower: includePower,
            includeThermistors: includeThermistors,
            includeCells: includeCells,
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J,
            adapterCutoffKey: nil
        )
    }

    func readTelemetrySnapshot(
        includeSystemPower: Bool,
        includeAdapterPower: Bool,
        includeBatteryPower: Bool,
        includeThermistors: Bool,
        includeCells: Bool,
        includeBCLM: Bool,
        includeCH0J: Bool,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> SMCTelemetrySnapshot {
        lock.lock(); defer { lock.unlock() }
        lastSnapshotAdapterCutoffKey = adapterCutoffKey
        return SMCTelemetrySnapshot(
            bclm: includeBCLM ? Int(bclm) : nil,
            ch0j: includeCH0J ? (adapterCutoff ? 1 : 0) : nil
        )
    }
}

final class MockBatteryReader: BatteryReading, @unchecked Sendable {
    private let lock = NSLock()
    var telemetry: BatteryTelemetry
    var diagnostics: BatteryIORegistryDiagnostics
    private(set) var lastAdapterCutoffKey: AdapterCutoffKey? = nil

    init(
        telemetry: BatteryTelemetry = CoreTestSupport.makeTelemetry(),
        diagnostics: BatteryIORegistryDiagnostics = BatteryIORegistryDiagnostics(servicePresent: true)
    ) {
        self.telemetry = telemetry
        self.diagnostics = diagnostics
    }

    func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy
    ) -> BatteryTelemetry {
        readTelemetry(smc: smc, ch0jCapability: ch0jCapability, strategy: strategy, adapterCutoffKey: nil)
    }

    func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> BatteryTelemetry {
        lock.lock(); defer { lock.unlock() }
        lastAdapterCutoffKey = adapterCutoffKey
        return telemetry
    }

    func readDiagnosticDump() -> BatteryIORegistryDiagnostics {
        lock.lock(); defer { lock.unlock() }
        return diagnostics
    }
}
