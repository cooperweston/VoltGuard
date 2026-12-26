import Foundation
@testable import VoltGuardCore
@testable import VoltGuardDaemonKit

final class SimulatedPowerUI: PowerUIControlling, @unchecked Sendable {
    private let lock = NSLock()
    var probeResult: PowerUIProbeResult
    var limit: Int
    var enabled: Bool
    var failSetLimit: Error?
    var failDisable: Error?
    private(set) var getLimitCalls = 0
    private(set) var setLimitCalls: [Int] = []
    private(set) var disableCalls = 0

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
        lock.lock(); defer { lock.unlock() }
        return probeResult
    }

    func getLimit() throws -> (limit: Int, enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        getLimitCalls += 1
        return (limit, enabled)
    }

    func setLimit(_ limit: Int) throws {
        lock.lock(); defer { lock.unlock() }
        setLimitCalls.append(limit)
        if let failSetLimit { throw failSetLimit }
        self.limit = limit
        self.enabled = limit < 100
    }

    func disable() throws {
        lock.lock(); defer { lock.unlock() }
        disableCalls += 1
        if let failDisable { throw failDisable }
        self.limit = 100
        self.enabled = false
    }
}

final class SimulatedSMC: SMCControlling, @unchecked Sendable {
    private let lock = NSLock()
    var backend: ChargeControlBackend
    var supportedNativeLimits: [Int]
    var bclm: UInt8
    var forcedReadbackBCLM: UInt8?
    var ch0jCapability: CH0JCapability
    var adapterKey: AdapterCutoffKey?
    var adapterCutoff: Bool
    var chargingInhibited: Bool
    var firmwareState: SMCFirmwareLimitState
    var writeChargingInhibitedError: Error?
    var writeAdapterCutoffError: Error?
    var writeBCLMError: Error?
    var eventLog: EventRecorder?
    struct SnapshotCall: Equatable {
        var includeBCLM: Bool
        var includeCH0J: Bool
        var adapterCutoffKey: AdapterCutoffKey?
    }

    private(set) var readBCLMCalls = 0
    private(set) var readChargingInhibitedCalls = 0
    private(set) var readFirmwareCalls = 0
    private(set) var snapshotCalls: [SnapshotCall] = []
    private(set) var bclmWrites: [UInt8] = []
    private(set) var adapterCutoffWrites: [Bool] = []
    private(set) var chargingInhibitedWrites: [Bool] = []
    private(set) var firmwareWrites: [SMCFirmwareLimitState] = []
    private(set) var resetCalls = 0

    init(
        backend: ChargeControlBackend = .intelBCLM,
        supportedNativeLimits: [Int] = [],
        bclm: UInt8 = 77,
        ch0jCapability: CH0JCapability = .supported,
        adapterKey: AdapterCutoffKey? = .ch0j,
        adapterCutoff: Bool = false,
        chargingInhibited: Bool = false,
        firmwareState: SMCFirmwareLimitState = SMCFirmwareLimitState(active: false, lower: 75, upper: 80),
        eventLog: EventRecorder? = nil
    ) {
        self.backend = backend
        self.supportedNativeLimits = supportedNativeLimits
        self.bclm = bclm
        self.ch0jCapability = ch0jCapability
        self.adapterKey = adapterKey
        self.adapterCutoff = adapterCutoff
        self.chargingInhibited = chargingInhibited
        self.firmwareState = firmwareState
        self.eventLog = eventLog
    }

    func readBCLM() throws -> UInt8 {
        lock.lock(); defer { lock.unlock() }
        readBCLMCalls += 1
        return forcedReadbackBCLM ?? bclm
    }

    func writeBCLM(_ value: UInt8) throws {
        lock.lock(); defer { lock.unlock() }
        bclmWrites.append(value)
        eventLog?.record("smc.writeBCLM(\(value))")
        if let writeBCLMError { throw writeBCLMError }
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
        if backend == .appleSiliconPowerUI, let pui = powerUI?.probe(), pui.supported {
            return (.appleSiliconPowerUI, pui.availableLimits)
        }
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
        adapterCutoffWrites.append(inhibited)
        eventLog?.record("smc.writeAdapterCutoff(\(inhibited), \(key.rawValue))")
        if let writeAdapterCutoffError { throw writeAdapterCutoffError }
        adapterCutoff = inhibited
    }

    func readChargingInhibited(backend: ChargeControlBackend) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        readChargingInhibitedCalls += 1
        return chargingInhibited
    }

    func writeChargingInhibited(_ inhibited: Bool, backend: ChargeControlBackend) throws {
        lock.lock(); defer { lock.unlock() }
        chargingInhibitedWrites.append(inhibited)
        eventLog?.record("smc.writeChargingInhibited(\(inhibited))")
        if let writeChargingInhibitedError { throw writeChargingInhibitedError }
        chargingInhibited = inhibited
    }

    func readFirmwareChargeLimit() throws -> SMCFirmwareLimitState {
        lock.lock(); defer { lock.unlock() }
        readFirmwareCalls += 1
        return firmwareState
    }

    func writeFirmwareChargeLimit(active: Bool, lower: UInt8, upper: UInt8) throws {
        lock.lock(); defer { lock.unlock() }
        let state = SMCFirmwareLimitState(active: active, lower: lower, upper: upper)
        firmwareWrites.append(state)
        eventLog?.record("smc.writeFirmware(\(active),\(lower),\(upper))")
        firmwareState = state
    }

    func resetToAppleDefaults(ch0jCapability: CH0JCapability) -> SMCClient.HardwareResetResult {
        resetHardwareToAppleDefaults(
            backend: backend,
            adapterKey: adapterKey,
            ch0jCapability: ch0jCapability,
            powerUI: nil
        )
    }

    func resetHardwareToAppleDefaults(
        backend: ChargeControlBackend,
        adapterKey: AdapterCutoffKey?,
        ch0jCapability: CH0JCapability,
        powerUI: (any PowerUIControlling)?
    ) -> SMCClient.HardwareResetResult {
        lock.lock(); defer { lock.unlock() }
        resetCalls += 1
        eventLog?.record("smc.reset(\(backend.rawValue))")
        bclm = 100
        chargingInhibited = false
        firmwareState = SMCFirmwareLimitState(active: false, lower: 95, upper: 100)
        adapterCutoff = false
        if backend == .appleSiliconPowerUI {
            try? powerUI?.disable()
        }
        let status: SMCClient.CH0JResetStatus = ch0jCapability == .notPresent ? .notPresent : .verifiedZero
        return SMCClient.HardwareResetResult(bclmApplied: true, ch0jCleared: true, ch0jStatus: status)
    }

    func readThermistors() -> [String: Double] {
        ["TB0T": 34.5, "TB1T": 33.8]
    }

    func readPowerMetrics() -> (systemW: Double?, adapterW: Double?, batteryW: Double?) {
        (32.0, 60.0, 28.0)
    }

    func readCellVoltages() -> [Int] {
        [4080, 4081, 4080]
    }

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
        snapshotCalls.append(SnapshotCall(
            includeBCLM: includeBCLM,
            includeCH0J: includeCH0J,
            adapterCutoffKey: adapterCutoffKey
        ))
        return SMCTelemetrySnapshot(
            systemW: includeSystemPower ? 32.0 : nil,
            adapterW: includeAdapterPower ? 60.0 : nil,
            batteryW: includeBatteryPower ? 28.0 : nil,
            thermistors: includeThermistors ? ["TB0T": 34.5, "TB1T": 33.8] : [:],
            cellVoltages: includeCells ? [4080, 4081, 4080] : [],
            bclm: includeBCLM ? Int(forcedReadbackBCLM ?? bclm) : nil,
            ch0j: includeCH0J ? (adapterCutoff ? 1 : 0) : nil
        )
    }
}

final class SimulatedBatteryReader: BatteryReading, @unchecked Sendable {
    struct RecordedRead: Sendable {
        var strategy: SMCReadStrategy
        var adapterCutoffKey: AdapterCutoffKey?
    }

    private let lock = NSLock()
    var telemetry: BatteryTelemetry
    private(set) var readCount = 0
    private(set) var recordedReads: [RecordedRead] = []

    init(
        telemetry: BatteryTelemetry = BatteryTelemetry(
            timestamp: Date(),
            isSampleValid: true,
            hasSocReading: true,
            uiSoc: 72,
            rawSoc: 69,
            currentCapacityMah: 5200,
            maxCapacityMah: 7370,
            designCapacityMah: 8790,
            healthPercent: 83.8,
            cycleCount: 214,
            voltageMv: 12_100,
            amperageMa: 500,
            batteryPowerWatts: 6.0,
            systemPowerWatts: 32.0,
            adapterPowerWatts: 38.0,
            temperatureC: 34.5,
            hasTemperatureReading: true,
            temperatureIsFresh: true,
            externalConnected: true,
            isCharging: true
        )
    ) {
        self.telemetry = telemetry
    }

    func setTelemetry(_ newTelemetry: BatteryTelemetry) {
        lock.lock()
        telemetry = newTelemetry
        lock.unlock()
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
        lock.lock()
        defer { lock.unlock() }
        readCount += 1
        recordedReads.append(RecordedRead(strategy: strategy, adapterCutoffKey: adapterCutoffKey))
        var copy = telemetry
        copy.timestamp = Date()
        if let smc {
            switch strategy {
            case .full:
                let snap = smc.readTelemetrySnapshot(
                    includeSystemPower: true,
                    includeAdapterPower: copy.externalConnected,
                    includeBatteryPower: true,
                    includeThermistors: true,
                    includeCells: false,
                    includeBCLM: true,
                    includeCH0J: ch0jCapability == .supported,
                    adapterCutoffKey: adapterCutoffKey
                )
                copy.smcBclm = snap.bclm
                copy.smcBclmFresh = (snap.bclm != nil)
                copy.smcCh0j = snap.ch0j
                copy.smcCh0jFresh = (snap.ch0j != nil)
            case .fast(let knownBclm, let knownCh0j, _):
                copy.smcBclm = knownBclm
                copy.smcCh0j = knownCh0j
            case .powerOnly(let knownBclm, let knownCh0j, _):
                copy.smcBclm = knownBclm
                copy.smcCh0j = knownCh0j
            case .controlLoop(let knownBclm, let knownCh0j, _, _, _, let verifyBclm, let readBclm):
                copy.smcBclm = knownBclm
                copy.smcCh0j = knownCh0j
                let needBclm = readBclm && (verifyBclm || knownBclm == nil)
                let needCh0j = verifyBclm && (ch0jCapability == .supported)
                if needBclm || needCh0j {
                    let snap = smc.readTelemetrySnapshot(
                        includeSystemPower: false,
                        includeAdapterPower: false,
                        includeBatteryPower: false,
                        includeThermistors: false,
                        includeCells: false,
                        includeBCLM: needBclm,
                        includeCH0J: needCh0j,
                        adapterCutoffKey: adapterCutoffKey
                    )
                    if let b = snap.bclm {
                        copy.smcBclm = b
                        copy.smcBclmFresh = true
                    }
                    if let c = snap.ch0j {
                        copy.smcCh0j = c
                        copy.smcCh0jFresh = true
                    }
                }
            }
        }
        return copy
    }

    func readDiagnosticDump() -> BatteryIORegistryDiagnostics {
        BatteryIORegistryDiagnostics(servicePresent: true)
    }
}

final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [String] = []

    func record(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

final class SimulatedPowerWatcher: PowerWatching, @unchecked Sendable {
    private let lock = NSLock()
    let onWillSleep: @Sendable () -> Void
    let onWake: @Sendable () -> Void
    let onPowerSourceChanged: @Sendable () -> Void
    private let startSucceeds: Bool
    private let eventLog: EventRecorder?
    private var operational = false

    var isOperational: Bool {
        lock.lock(); defer { lock.unlock() }
        return operational
    }

    init(
        startSucceeds: Bool = true,
        eventLog: EventRecorder? = nil,
        onWillSleep: @escaping @Sendable () -> Void,
        onWake: @escaping @Sendable () -> Void,
        onPowerSourceChanged: @escaping @Sendable () -> Void
    ) {
        self.startSucceeds = startSucceeds
        self.eventLog = eventLog
        self.onWillSleep = onWillSleep
        self.onWake = onWake
        self.onPowerSourceChanged = onPowerSourceChanged
    }

    @discardableResult
    func start() -> Bool {
        lock.lock()
        operational = startSucceeds
        lock.unlock()
        eventLog?.record("powerWatcher.start(\(startSucceeds))")
        return startSucceeds
    }

    func stop() {
        lock.lock()
        operational = false
        lock.unlock()
        eventLog?.record("powerWatcher.stop")
    }
}

final class DaemonTestHarness {
    let tempDir: URL
    let socketPath: String
    let configPath: String
    let runtimeStatePath: String
    let supportDir: String
    let smc: SimulatedSMC
    let powerUI: SimulatedPowerUI
    let batteryReader: SimulatedBatteryReader
    let eventLog: EventRecorder
    var watcher: SimulatedPowerWatcher?
    let daemon: DaemonService
    let client: VoltGuardIPCClient

    init(
        smc: SimulatedSMC = SimulatedSMC(),
        powerUI: SimulatedPowerUI = SimulatedPowerUI(),
        batteryReader: SimulatedBatteryReader = SimulatedBatteryReader(),
        watcherStartSucceeds: Bool = true,
        authorizeMutation: (@Sendable (uid_t, gid_t) -> Bool)? = nil,
        preSeedConfig: Data? = nil,
        preSeedRuntimeState: Data? = nil,
        createStaleSocket: Bool = false,
        eventLog: EventRecorder = EventRecorder()
    ) throws {
        let shortID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoltGuardDaemonTest-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)

        self.tempDir = supportURL
        self.supportDir = supportURL.path
        self.configPath = supportURL.appendingPathComponent("config.json").path
        self.runtimeStatePath = supportURL.appendingPathComponent("runtime-state.json").path
        // Stay well under macOS 104-byte sockaddr_un.sun_path limit.
        self.socketPath = "/tmp/vg-\(shortID).sock"

        if let preSeedConfig {
            try preSeedConfig.write(to: URL(fileURLWithPath: configPath))
        }
        if let preSeedRuntimeState {
            try preSeedRuntimeState.write(to: URL(fileURLWithPath: runtimeStatePath))
        }
        if createStaleSocket {
            FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8))
        }

        self.smc = smc
        self.powerUI = powerUI
        self.batteryReader = batteryReader
        self.eventLog = eventLog
        if smc.eventLog == nil {
            smc.eventLog = eventLog
        }

        let cfg = DaemonConfiguration(
            socketPath: socketPath,
            socketMode: 0o600,
            configPath: configPath,
            runtimeStatePath: runtimeStatePath,
            supportDir: supportDir,
            enableSleepAssertions: false,
            enableDarwinNotify: false,
            authorizeMutation: authorizeMutation
        )

        var capturedWatcher: SimulatedPowerWatcher?
        self.daemon = try DaemonService(
            configuration: cfg,
            smc: smc,
            powerUI: powerUI,
            batteryReader: batteryReader,
            powerWatcherFactory: { onSleep, onWake, onPower in
                let w = SimulatedPowerWatcher(
                    startSucceeds: watcherStartSucceeds,
                    eventLog: eventLog,
                    onWillSleep: onSleep,
                    onWake: onWake,
                    onPowerSourceChanged: onPower
                )
                capturedWatcher = w
                return w
            }
        )
        try self.daemon.start()
        self.watcher = capturedWatcher
        self.client = VoltGuardIPCClient(socketPath: socketPath)
    }

    func tearDown() {
        daemon.shutdown(reason: "test-teardown")
        try? FileManager.default.removeItem(atPath: socketPath)
        try? FileManager.default.removeItem(at: tempDir)
    }
}
