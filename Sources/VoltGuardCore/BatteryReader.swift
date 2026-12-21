import Foundation
import IOKit

public struct BatteryReader: Sendable {
    public init() {}

    public func readTelemetry(
        smc: SMCClient? = nil,
        ch0jCapability: CH0JCapability = .unknown
    ) -> BatteryTelemetry {
        let props = Self.readAppleSmartBatteryProperties()
        let batteryData = props["BatteryData"] as? [String: Any]
        let powerTelemetry = props["PowerTelemetryData"] as? [String: Any]
        let adapterDetails = props["AdapterDetails"] as? [String: Any]

        // Capacities & health
        let currentCapacityMah = Self.intValue(props["AppleRawCurrentCapacity"])
            ?? Self.intValue(props["CurrentCapacity"])
            ?? 0
        let maxCapacityMah = Self.intValue(props["AppleRawMaxCapacity"])
            ?? Self.intValue(props["MaxCapacity"])
            ?? 0
        let designCapacityMah = Self.intValue(props["DesignCapacity"]) ?? 0
        let healthPercent: Double = designCapacityMah > 0
            ? (Double(maxCapacityMah) / Double(designCapacityMah)) * 100.0
            : 0.0

        // UI SoC & Raw SoC
        let fallbackSoc: Int = {
            let cur = Self.intValue(props["CurrentCapacity"]) ?? 0
            let maxCap = Self.intValue(props["MaxCapacity"]) ?? 0
            guard maxCap > 0 else { return 0 }
            return Int((Double(cur) / Double(maxCap) * 100.0).rounded())
        }()
        let uiSoc = max(0, min(100, Self.intValue(batteryData?["UISoc"]) ?? fallbackSoc))
        let rawSoc = max(0, min(100, Self.intValue(batteryData?["StateOfCharge"]) ?? uiSoc))

        // Cycles, voltage, amperage
        let cycleCount = Self.intValue(props["CycleCount"]) ?? 0
        let designCycleCount = Self.intValue(props["DesignCycleCount9C"]) ?? 1000
        let voltageMv = Self.intValue(props["Voltage"]) ?? 0
        let amperageMa = Self.signedIntValue(props["Amperage"])
            ?? Self.signedIntValue(props["InstantAmperage"])
            ?? 0

        // Connection / charge state
        let externalConnected = Self.boolValue(props["ExternalConnected"]) ?? false
        let isCharging = Self.boolValue(props["IsCharging"]) ?? false
        let fullyCharged = Self.boolValue(props["FullyCharged"]) ?? false
        let timeRemainingMin: Int? = {
            guard let t = Self.intValue(props["TimeRemaining"]), t >= 0, t < 65535 else {
                return nil
            }
            return t
        }()

        // Adapter info
        let adapterRatedWatts = Self.intValue(adapterDetails?["Watts"]) ?? 0
        let adapterName: String = {
            if let name = adapterDetails?["Name"] as? String, !name.isEmpty {
                return name
            }
            if let desc = adapterDetails?["Description"] as? String, !desc.isEmpty {
                return desc
            }
            return "None"
        }()
        let adapterVoltageMv = Self.intValue(adapterDetails?["AdapterVoltage"]) ?? 0
        let adapterCurrentMa = Self.intValue(adapterDetails?["Current"]) ?? 0

        // SMC reads (optional)
        let smcPower = smc?.readPowerMetrics()
        let smcThermistors = smc?.readThermistors() ?? [:]
        let smcCells = smc?.readCellVoltages() ?? []
        let smcBclm: Int? = smc.flatMap { try? Int($0.readBCLM()) }
        let smcCh0j: Int? = (ch0jCapability == .supported)
            ? smc.flatMap { try? Int($0.readCH0J()) }
            : nil

        // Power metrics (Watts)
        let batteryPowerWatts: Double = smcPower?.batteryW
            ?? ((Double(voltageMv) / 1000.0) * (Double(amperageMa) / 1000.0))

        let systemPowerWatts: Double = smcPower?.systemW
            ?? Self.doubleValue(powerTelemetry?["SystemLoad"]).map { $0 / 1000.0 }
            ?? Self.doubleValue(batteryData?["SystemPower"])
            ?? 0.0

        let adapterPowerWatts: Double = smcPower?.adapterW
            ?? Self.doubleValue(powerTelemetry?["SystemPowerIn"]).map { $0 / 1000.0 }
            ?? Self.doubleValue(batteryData?["AdapterPower"])
            ?? 0.0

        // Cell voltages & delta
        let ioregCells: [Int] = (batteryData?["CellVoltage"] as? [Any])?
            .compactMap { Self.intValue($0) }
            .filter { $0 > 0 } ?? []
        let cellVoltagesMv = !smcCells.isEmpty ? smcCells : ioregCells
        let cellDeltaMv: Int = {
            guard cellVoltagesMv.count >= 2,
                  let minV = cellVoltagesMv.min(),
                  let maxV = cellVoltagesMv.max() else {
                return 0
            }
            return maxV - minV
        }()

        // Temperature (°C): prefer max of SMC thermistors, fallback to AppleSmartBattery.Temperature (deci-Kelvin)
        let temperatureC: Double = {
            if let maxThermistor = smcThermistors.values.max() {
                return maxThermistor
            }
            if let rawTemp = Self.intValue(props["Temperature"]), rawTemp > 0 {
                return Double(rawTemp) / 10.0 - 273.15
            }
            return 0.0
        }()

        return BatteryTelemetry(
            timestamp: Date(),
            uiSoc: uiSoc,
            rawSoc: rawSoc,
            currentCapacityMah: currentCapacityMah,
            maxCapacityMah: maxCapacityMah,
            designCapacityMah: designCapacityMah,
            healthPercent: healthPercent,
            cycleCount: cycleCount,
            designCycleCount: designCycleCount,
            voltageMv: voltageMv,
            amperageMa: amperageMa,
            batteryPowerWatts: batteryPowerWatts,
            systemPowerWatts: systemPowerWatts,
            adapterPowerWatts: adapterPowerWatts,
            adapterRatedWatts: adapterRatedWatts,
            adapterName: adapterName,
            adapterVoltageMv: adapterVoltageMv,
            adapterCurrentMa: adapterCurrentMa,
            cellVoltagesMv: cellVoltagesMv,
            cellDeltaMv: cellDeltaMv,
            temperatureC: temperatureC,
            thermistorTempsC: smcThermistors,
            externalConnected: externalConnected,
            isCharging: isCharging,
            fullyCharged: fullyCharged,
            timeRemainingMin: timeRemainingMin,
            smcBclm: smcBclm,
            smcCh0j: smcCh0j
        )
    }

    // MARK: - IORegistry Helpers

    private static func readAppleSmartBatteryProperties() -> [String: Any] {
        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            return [:]
        }
        defer { IOObjectRelease(service) }

        var propertiesRef: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0)
        guard kr == kIOReturnSuccess, let cfDict = propertiesRef?.takeRetainedValue() else {
            return [:]
        }
        return (cfDict as NSDictionary) as? [String: Any] ?? [:]
    }

    internal static func intValue(_ value: Any?) -> Int? {
        if let num = value as? NSNumber {
            return num.intValue
        }
        return value as? Int
    }

    internal static func signedIntValue(_ value: Any?) -> Int? {
        if let num = value as? NSNumber {
            // Handles both signed SInt64 and unsigned two's-complement UInt64 from IORegistry.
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
