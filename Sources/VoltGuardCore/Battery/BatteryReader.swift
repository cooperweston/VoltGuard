import Foundation

/// Controls how much AppleSMC I/O `BatteryReader` performs on top of selective IOKit reads.
public enum SMCReadStrategy: Sendable {
    /// Live SMC read for power metrics, thermistors, BCLM, and CH0J (cells only if IOKit missing).
    case full
    /// Uses selective IOKit properties and caller-supplied cached SMC values without querying AppleSMC.
    case fast(knownBclm: Int?, knownCh0j: Int?, cachedThermistors: [String: Double])
    /// Reads only SMC power keys (PSTR/PDTR/B0AP), skipping thermistors, cells, BCLM, and CH0J.
    case powerOnly(knownBclm: Int?, knownCh0j: Int?, cachedThermistors: [String: Double])
    /// Control-loop read: samples SMC thermistors when approaching `heatCheckThresholdC` (within 4°C),
    /// while heat-paused, when IOKit temperature is missing, or during periodic verification ticks.
    case controlLoop(
        knownBclm: Int?,
        knownCh0j: Int?,
        cachedThermistors: [String: Double],
        heatCheckThresholdC: Double?,
        heatPaused: Bool = false,
        verifyBclm: Bool,
        readBclm: Bool = true
    )
}

public protocol BatteryReading: Sendable {
    func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy
    ) -> BatteryTelemetry
    func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> BatteryTelemetry
    func readDiagnosticDump() -> BatteryIORegistryDiagnostics
}

public extension BatteryReading {
    func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> BatteryTelemetry {
        readTelemetry(smc: smc, ch0jCapability: ch0jCapability, strategy: strategy)
    }
}

public struct BatteryReader: BatteryReading, Sendable {
    public init() {}

    public func readDiagnosticDump() -> BatteryIORegistryDiagnostics {
        SmartBatteryServiceCache.shared.readDiagnosticDump()
    }

    internal struct ResolvedCapacities: Equatable {
        var currentCapacityMah: Int
        var maxCapacityMah: Int
        var uiSoc: Int?
        var rawSoc: Int?
    }

    internal static func resolveCapacities(
        legacyCurrent: Int?,
        legacyCapacity: Int?,
        topAppleRawCurrent: Int?,
        topAppleRawMax: Int?,
        topNominalChargeCapacity: Int?,
        batteryDataAppleRawCurrent: Int?,
        batteryDataAppleRawMax: Int?,
        batteryDataUISoc: Int?,
        batteryDataRawSoc: Int?
    ) -> ResolvedCapacities {
        // Apple Silicon & macOS 27 expose percentage (0..100) in LegacyBatteryInfo.Capacity;
        // real mAh values live in AppleRawMaxCapacity (top-level or inside BatteryData).
        let maxMah: Int = {
            if let v = topAppleRawMax, v > 0 { return v }
            if let v = batteryDataAppleRawMax, v > 0 { return v }
            if let v = topNominalChargeCapacity, v > 0 { return v }
            if let v = legacyCapacity, v > 100 { return v }
            return 0
        }()

        let legacyIsPercentage = (legacyCapacity == 100)
        let uiSoc: Int? = {
            if let direct = batteryDataUISoc {
                return max(0, min(100, direct))
            }
            if legacyIsPercentage, let pct = legacyCurrent, (0...100).contains(pct) {
                return pct
            }
            if let cur = legacyCurrent, let maxC = legacyCapacity, maxC > 0, cur >= 0 {
                return max(0, min(100, Int((Double(cur) / Double(maxC) * 100.0).rounded())))
            }
            if let cur = topAppleRawCurrent ?? batteryDataAppleRawCurrent, maxMah > 0, cur >= 0 {
                return max(0, min(100, Int((Double(cur) / Double(maxMah) * 100.0).rounded())))
            }
            return nil
        }()

        let currentMah: Int = {
            if let v = topAppleRawCurrent, v >= 0 { return v }
            if let v = batteryDataAppleRawCurrent, v >= 0 { return v }
            if let v = legacyCurrent, let maxC = legacyCapacity, maxC > 100, v >= 0 { return v }
            if let soc = uiSoc, maxMah > 100 {
                return Int((Double(maxMah) * Double(soc) / 100.0).rounded())
            }
            return 0
        }()

        let rawSoc = uiSoc.map { fallback in
            max(0, min(100, batteryDataRawSoc ?? fallback))
        }

        return ResolvedCapacities(
            currentCapacityMah: currentMah,
            maxCapacityMah: maxMah,
            uiSoc: uiSoc,
            rawSoc: rawSoc
        )
    }

    public func readTelemetry(
        smc: (any SMCControlling)? = nil,
        ch0jCapability: CH0JCapability = .unknown,
        strategy: SMCReadStrategy = .full
    ) -> BatteryTelemetry {
        readTelemetry(
            smc: smc,
            ch0jCapability: ch0jCapability,
            strategy: strategy,
            adapterCutoffKey: nil
        )
    }

    public func readTelemetry(
        smc: (any SMCControlling)?,
        ch0jCapability: CH0JCapability,
        strategy: SMCReadStrategy,
        adapterCutoffKey: AdapterCutoffKey?
    ) -> BatteryTelemetry {
        let includeExtended: Bool
        switch strategy {
        case .controlLoop:
            includeExtended = false
        case .full, .fast, .powerOnly:
            includeExtended = true
        }
        let raw = SmartBatteryServiceCache.shared.readSnapshot(includeExtendedDetails: includeExtended)

        let healthPercent: Double = raw.designCapacityMah > 0
            ? (Double(raw.maxCapacityMah) / Double(raw.designCapacityMah)) * 100.0
            : 0.0

        let iokitTempC: Double? = raw.temperatureRaw.flatMap { t in
            guard t > 0 else { return nil }
            let celsius = Double(t) / 10.0 - 273.15
            return (celsius > 0.0 && celsius <= 110.0) ? celsius : nil
        }

        var smcSystemW: Double? = nil
        var smcAdapterW: Double? = nil
        var smcBatteryW: Double? = nil
        var smcThermistors: [String: Double] = [:]
        var freshSmcThermistors = false
        var smcCells: [Int] = []
        var smcBclm: Int? = nil
        var smcCh0j: Int? = nil
        var smcBclmFresh = false
        var smcCh0jFresh = false

        switch strategy {
        case .full:
            if let smc {
                // Skip SMC BC1V-BC3V when AppleSmartBattery already supplied cell voltages,
                // and skip PDTR when unplugged (adapter input is 0 W).
                let needSmcCells = raw.ioregCells.isEmpty
                let snap = smc.readTelemetrySnapshot(
                    includeSystemPower: true,
                    includeAdapterPower: raw.externalConnected,
                    includeBatteryPower: true,
                    includeThermistors: true,
                    includeCells: needSmcCells,
                    includeBCLM: true,
                    includeCH0J: ch0jCapability == .supported,
                    adapterCutoffKey: adapterCutoffKey
                )
                smcSystemW = snap.systemW
                smcAdapterW = raw.externalConnected ? snap.adapterW : 0.0
                smcBatteryW = snap.batteryW
                smcThermistors = snap.thermistors
                freshSmcThermistors = !snap.thermistors.isEmpty
                smcCells = snap.cellVoltages
                smcBclm = snap.bclm
                smcCh0j = snap.ch0j
                smcBclmFresh = (snap.bclm != nil)
                smcCh0jFresh = (snap.ch0j != nil)
            }

        case .fast(let knownBclm, let knownCh0j, let cachedThermistors):
            smcBclm = knownBclm
            smcCh0j = knownCh0j
            smcThermistors = cachedThermistors

        case .powerOnly(let knownBclm, let knownCh0j, let cachedThermistors):
            smcBclm = knownBclm
            smcCh0j = knownCh0j
            smcThermistors = cachedThermistors
            if let smc {
                let snap = smc.readTelemetrySnapshot(
                    includeSystemPower: true,
                    includeAdapterPower: raw.externalConnected,
                    includeBatteryPower: true,
                    includeThermistors: false,
                    includeCells: false,
                    includeBCLM: false,
                    includeCH0J: false
                )
                smcSystemW = snap.systemW
                smcAdapterW = raw.externalConnected ? snap.adapterW : 0.0
                smcBatteryW = snap.batteryW
            }

        case .controlLoop(let knownBclm, let knownCh0j, let cachedThermistors, let heatThresholdC, let heatPaused, let verifyBclm, let readBclm):
            smcBclm = knownBclm
            smcCh0j = knownCh0j
            smcThermistors = cachedThermistors

            if let smc {
                let needThermistors: Bool = {
                    guard let threshold = heatThresholdC else { return false }
                    if heatPaused || verifyBclm { return true }
                    guard let live = iokitTempC, live > 0 else { return true }
                    return live >= (threshold - 4.0)
                }()
                let needBclm = readBclm && (verifyBclm || (knownBclm == nil))
                let needCh0j = verifyBclm && (ch0jCapability == .supported)
                if needThermistors || needBclm || needCh0j {
                    let snap = smc.readTelemetrySnapshot(
                        includeSystemPower: false,
                        includeAdapterPower: false,
                        includeBatteryPower: false,
                        includeThermistors: needThermistors,
                        includeCells: false,
                        includeBCLM: needBclm,
                        includeCH0J: needCh0j,
                        adapterCutoffKey: adapterCutoffKey
                    )
                    if needThermistors && !snap.thermistors.isEmpty {
                        smcThermistors = snap.thermistors
                        freshSmcThermistors = true
                    }
                    if let b = snap.bclm {
                        smcBclm = b
                        smcBclmFresh = true
                    }
                    if let c = snap.ch0j {
                        smcCh0j = c
                        smcCh0jFresh = true
                    }
                }
            }
        }

        let batteryPowerWatts: Double = smcBatteryW
            ?? ((Double(raw.voltageMv) / 1000.0) * (Double(raw.amperageMa) / 1000.0))

        let adapterPowerWatts: Double = smcAdapterW
            ?? (raw.externalConnected ? (raw.adapterPowerInW ?? 0.0) : 0.0)

        let derivedSystemW: Double = raw.externalConnected && adapterPowerWatts > 0
            ? max(0.0, adapterPowerWatts - batteryPowerWatts)
            : abs(batteryPowerWatts)
        let systemPowerWatts: Double = smcSystemW
            ?? raw.systemLoadW
            ?? derivedSystemW

        let cellSourceIsSMC = raw.ioregCells.isEmpty && !smcCells.isEmpty
        let cellVoltagesMv = !raw.ioregCells.isEmpty ? raw.ioregCells : smcCells
        let cellDeltaMv: Int = {
            guard cellVoltagesMv.count >= 2 else { return 0 }
            var minV = cellVoltagesMv[0]
            var maxV = cellVoltagesMv[0]
            for v in cellVoltagesMv.dropFirst() {
                if v < minV { minV = v }
                if v > maxV { maxV = v }
            }
            return maxV - minV
        }()

        // Distinguish fresh readings from cached display fallbacks so stale temperatures never clear heat latches.
        let (resolvedTempC, temperatureIsFresh): (Double?, Bool) = {
            if freshSmcThermistors, let maxThermistor = smcThermistors.values.max(), maxThermistor > 0 {
                return (maxThermistor, true)
            }
            if let live = iokitTempC, live > 0 {
                return (live, true)
            }
            if let cached = smcThermistors.values.max(), cached > 0 {
                return (cached, false)
            }
            return (nil, false)
        }()
        let hasTemperatureReading = (resolvedTempC != nil)
        let temperatureC = resolvedTempC ?? 0.0

        return BatteryTelemetry(
            timestamp: Date(),
            isSampleValid: raw.isSampleValid,
            hasSocReading: raw.hasSocReading,
            uiSoc: raw.uiSoc,
            rawSoc: raw.rawSoc,
            currentCapacityMah: raw.currentCapacityMah,
            maxCapacityMah: raw.maxCapacityMah,
            designCapacityMah: raw.designCapacityMah,
            healthPercent: healthPercent,
            cycleCount: raw.cycleCount,
            designCycleCount: raw.designCycleCount,
            designCycleCountReported: raw.designCycleCountReported,
            voltageMv: raw.voltageMv,
            amperageMa: raw.amperageMa,
            batteryPowerWatts: batteryPowerWatts,
            systemPowerWatts: systemPowerWatts,
            adapterPowerWatts: adapterPowerWatts,
            adapterRatedWatts: raw.adapterRatedWatts,
            adapterName: raw.adapterName,
            adapterVoltageMv: raw.adapterVoltageMv,
            adapterCurrentMa: raw.adapterCurrentMa,
            cellVoltagesMv: cellVoltagesMv,
            cellDeltaMv: cellDeltaMv,
            cellSourceIsSMC: cellSourceIsSMC,
            temperatureC: temperatureC,
            hasTemperatureReading: hasTemperatureReading,
            temperatureIsFresh: temperatureIsFresh,
            thermistorTempsC: smcThermistors,
            externalConnected: raw.externalConnected,
            isCharging: raw.isCharging,
            fullyCharged: raw.fullyCharged,
            timeRemainingMin: raw.timeRemainingMin,
            smcBclm: smcBclm,
            smcCh0j: smcCh0j,
            smcBclmFresh: smcBclmFresh,
            smcCh0jFresh: smcCh0jFresh
        )
    }

    internal static func intValue(_ value: Any?) -> Int? {
        if let num = value as? NSNumber {
            return num.intValue
        }
        return value as? Int
    }

    internal static func signedIntValue(_ value: Any?) -> Int? {
        if let num = value as? NSNumber {
            return Int(Int64(bitPattern: num.uint64Value))
        }
        return value as? Int
    }

    internal static func doubleValue(_ value: Any?) -> Double? {
        if let num = value as? NSNumber {
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let d = value as? Double, d.isFinite {
            return d
        }
        return nil
    }

    internal static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool {
            return b
        }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        return nil
    }
}
