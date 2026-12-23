import CoreFoundation
import Foundation
import IOKit

public struct BatteryIORegistryDiagnostics: Sendable, Equatable {
    public var servicePresent: Bool
    public var legacyCurrent: Int?
    public var legacyCapacity: Int?
    public var topAppleRawCurrentCapacity: Int?
    public var topAppleRawMaxCapacity: Int?
    public var topNominalChargeCapacity: Int?
    public var topDesignCapacity: Int?
    public var hasBatteryData: Bool = false
    public var batteryDataAppleRawMaxCapacity: Int?
    public var batteryDataAppleRawCurrentCapacity: Int?
    public var batteryDataDesignCapacity: Int?
    public var batteryDataUISoc: Int?
    public var batteryDataRawSoc: Int?
    public var hasPowerTelemetryData: Bool = false
    public var temperatureRaw: Int?
    public var temperatureDeciKelvinC: Double?
    public var temperatureCentiCelsiusC: Double?
}

/// Thread-safe cached handle to the `AppleSmartBattery` IORegistry entry plus immutable/semi-static fields.
internal final class SmartBatteryServiceCache: @unchecked Sendable {
    static let shared = SmartBatteryServiceCache()

    private let lock = NSLock()
    private var service: io_service_t = IO_OBJECT_NULL

    private var cachedDesignCapacity: Int?
    private var cachedDesignCycleCount: Int?
    private var cachedDesignCycleCountReported: Bool = true

    private var lastExternalConnected: Bool?
    private var lastAdapterReadNs: UInt64 = 0
    private var cachedAdapterRatedWatts: Int = 0
    private var cachedAdapterName: String = "None"
    private var cachedAdapterVoltageMv: Int = 0
    private var cachedAdapterCurrentMa: Int = 0

    // Cached BatteryData fields reused on lightweight control-loop ticks when LegacyBatteryInfo is unchanged.
    private var lastLegacyCurrent: Int?
    private var lastLegacyCapacity: Int?
    private var lastLegacyFlags: Int?
    private var lastBatteryDataReadNs: UInt64 = 0
    private var cachedUiSoc: Int?
    private var cachedRawSoc: Int?
    private var cachedRawMaxCapacityMah: Int?
    private var cachedRawCurrentCapacityMah: Int?
    private var cachedBatteryDataSysPower: Double?
    private var cachedBatteryDataAdpPower: Double?

    private nonisolated(unsafe) static let kLegacyBatteryInfo: CFString = "LegacyBatteryInfo" as CFString
    private nonisolated(unsafe) static let kBatteryData: CFString = "BatteryData" as CFString
    private nonisolated(unsafe) static let kPowerTelemetryData: CFString = "PowerTelemetryData" as CFString
    private nonisolated(unsafe) static let kAdapterDetails: CFString = "AdapterDetails" as CFString
    private nonisolated(unsafe) static let kDesignCapacity: CFString = "DesignCapacity" as CFString
    private nonisolated(unsafe) static let kDesignCycleCount9C: CFString = "DesignCycleCount9C" as CFString
    private nonisolated(unsafe) static let kAppleRawCurrentCapacity: CFString = "AppleRawCurrentCapacity" as CFString
    private nonisolated(unsafe) static let kAppleRawMaxCapacity: CFString = "AppleRawMaxCapacity" as CFString
    private nonisolated(unsafe) static let kNominalChargeCapacity: CFString = "NominalChargeCapacity" as CFString
    private nonisolated(unsafe) static let kExternalConnected: CFString = "ExternalConnected" as CFString
    private nonisolated(unsafe) static let kIsCharging: CFString = "IsCharging" as CFString
    private nonisolated(unsafe) static let kFullyCharged: CFString = "FullyCharged" as CFString
    private nonisolated(unsafe) static let kTimeRemaining: CFString = "TimeRemaining" as CFString
    private nonisolated(unsafe) static let kTemperature: CFString = "Temperature" as CFString

    private nonisolated(unsafe) static let kLegacyCurrent: CFString = "Current" as CFString
    private nonisolated(unsafe) static let kLegacyCapacity: CFString = "Capacity" as CFString
    private nonisolated(unsafe) static let kLegacyVoltage: CFString = "Voltage" as CFString
    private nonisolated(unsafe) static let kLegacyAmperage: CFString = "Amperage" as CFString
    private nonisolated(unsafe) static let kLegacyCycleCount: CFString = "Cycle Count" as CFString
    private nonisolated(unsafe) static let kLegacyFlags: CFString = "Flags" as CFString

    private nonisolated(unsafe) static let kUISoc: CFString = "UISoc" as CFString
    private nonisolated(unsafe) static let kStateOfCharge: CFString = "StateOfCharge" as CFString
    private nonisolated(unsafe) static let kCellVoltage: CFString = "CellVoltage" as CFString
    private nonisolated(unsafe) static let kCycleCount: CFString = "CycleCount" as CFString
    private nonisolated(unsafe) static let kSystemPower: CFString = "SystemPower" as CFString
    private nonisolated(unsafe) static let kAdapterPower: CFString = "AdapterPower" as CFString
    private nonisolated(unsafe) static let kSystemLoad: CFString = "SystemLoad" as CFString
    private nonisolated(unsafe) static let kSystemPowerIn: CFString = "SystemPowerIn" as CFString
    private nonisolated(unsafe) static let kSystemVoltageIn: CFString = "SystemVoltageIn" as CFString
    private nonisolated(unsafe) static let kSystemCurrentIn: CFString = "SystemCurrentIn" as CFString
    private nonisolated(unsafe) static let kWatts: CFString = "Watts" as CFString
    private nonisolated(unsafe) static let kName: CFString = "Name" as CFString
    private nonisolated(unsafe) static let kDescription: CFString = "Description" as CFString
    private nonisolated(unsafe) static let kAdapterVoltage: CFString = "AdapterVoltage" as CFString
    private nonisolated(unsafe) static let kCurrent: CFString = "Current" as CFString

    struct RawIOKitSnapshot {
        var isSampleValid: Bool = false
        var hasSocReading: Bool = false
        var uiSoc: Int = 0
        var rawSoc: Int = 0
        var currentCapacityMah: Int = 0
        var maxCapacityMah: Int = 0
        var designCapacityMah: Int = 0
        var cycleCount: Int = 0
        var designCycleCount: Int = 1000
        var designCycleCountReported: Bool = true
        var voltageMv: Int = 0
        var amperageMa: Int = 0
        var externalConnected: Bool = false
        var isCharging: Bool = false
        var fullyCharged: Bool = false
        var timeRemainingMin: Int? = nil
        var adapterRatedWatts: Int = 0
        var adapterName: String = "None"
        var adapterVoltageMv: Int = 0
        var adapterCurrentMa: Int = 0
        var ioregCells: [Int] = []
        var systemLoadW: Double? = nil
        var adapterPowerInW: Double? = nil
        var temperatureRaw: Int? = nil
    }

    deinit {
        if service != IO_OBJECT_NULL {
            IOObjectRelease(service)
        }
    }

    private func acquireServiceLocked() -> io_service_t {
        if service != IO_OBJECT_NULL {
            return service
        }
        let matching = IOServiceMatching("AppleSmartBattery")
        let s = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        service = s
        return s
    }

    private func resetServiceLocked() {
        if service != IO_OBJECT_NULL {
            IOObjectRelease(service)
            service = IO_OBJECT_NULL
        }
    }

    private static func readProp(_ service: io_service_t, _ key: CFString) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    func readSnapshot(includeExtendedDetails: Bool = true) -> RawIOKitSnapshot {
        lock.lock()
        defer { lock.unlock() }

        var svc = acquireServiceLocked()
        guard svc != IO_OBJECT_NULL else {
            return RawIOKitSnapshot()
        }

        var legacyCF = Self.readProp(svc, Self.kLegacyBatteryInfo)
        if legacyCF == nil {
            resetServiceLocked()
            svc = acquireServiceLocked()
            guard svc != IO_OBJECT_NULL else { return RawIOKitSnapshot() }
            legacyCF = Self.readProp(svc, Self.kLegacyBatteryInfo)
        }
        let legacyDict: CFDictionary? = (legacyCF != nil && CFGetTypeID(legacyCF!) == CFDictionaryGetTypeID())
            ? unsafeDowncast(legacyCF!, to: CFDictionary.self)
            : nil

        var snap = RawIOKitSnapshot()
        snap.isSampleValid = (legacyDict != nil)
        let legacyFlags = Self.cfDictInt(legacyDict, Self.kLegacyFlags)
        if let flags = legacyFlags {
            // AppleSmartBattery LegacyBatteryInfo Flags: bit 0 (0x1) = AC installed, bit 1 (0x2) = Charging
            snap.externalConnected = (flags & 0x01) != 0
            snap.isCharging = (flags & 0x02) != 0
        } else {
            snap.externalConnected = Self.cfBool(Self.readProp(svc, Self.kExternalConnected)) ?? false
            snap.isCharging = Self.cfBool(Self.readProp(svc, Self.kIsCharging)) ?? false
        }

        let rawCurCap = Self.cfDictInt(legacyDict, Self.kLegacyCurrent)
        let rawMaxCap = Self.cfDictInt(legacyDict, Self.kLegacyCapacity)
        let nowNs = DispatchTime.now().uptimeNanoseconds

        // BatteryData is a large nested dictionary; reuse it on lightweight control-loop ticks
        // when LegacyBatteryInfo has not changed within 30 seconds.
        let canReuseBatteryData = !includeExtendedDetails
            && legacyDict != nil
            && rawCurCap != nil && rawCurCap == lastLegacyCurrent
            && rawMaxCap != nil && rawMaxCap == lastLegacyCapacity
            && legacyFlags != nil && legacyFlags == lastLegacyFlags
            && cachedUiSoc != nil && cachedRawSoc != nil
            && cachedDesignCapacity != nil
            && lastBatteryDataReadNs != 0
            && (nowNs &- lastBatteryDataReadNs) < 30_000_000_000

        let batteryDict: CFDictionary?
        if canReuseBatteryData {
            batteryDict = nil
        } else {
            let batteryDataCF = Self.readProp(svc, Self.kBatteryData)
            batteryDict = (batteryDataCF != nil && CFGetTypeID(batteryDataCF!) == CFDictionaryGetTypeID())
                ? unsafeDowncast(batteryDataCF!, to: CFDictionary.self)
                : nil
        }

        let topAppleRawCur = Self.cfInt(Self.readProp(svc, Self.kAppleRawCurrentCapacity))
        let topAppleRawMax = Self.cfInt(Self.readProp(svc, Self.kAppleRawMaxCapacity))
        let topNominalCap = Self.cfInt(Self.readProp(svc, Self.kNominalChargeCapacity))
        let bdAppleRawCur = Self.cfDictInt(batteryDict, Self.kAppleRawCurrentCapacity)
        let bdAppleRawMax = Self.cfDictInt(batteryDict, Self.kAppleRawMaxCapacity)
        let bdUiSoc = Self.cfDictInt(batteryDict, Self.kUISoc)
        let bdRawSoc = Self.cfDictInt(batteryDict, Self.kStateOfCharge)

        snap.voltageMv = Self.cfDictInt(legacyDict, Self.kLegacyVoltage)
            ?? Self.cfDictInt(batteryDict, Self.kLegacyVoltage)
            ?? 0
        snap.amperageMa = Self.cfDictSignedInt(legacyDict, Self.kLegacyAmperage) ?? 0

        if let design = cachedDesignCapacity, design > 0 {
            snap.designCapacityMah = design
        } else {
            let design = Self.cfDictInt(batteryDict, Self.kDesignCapacity)
                ?? Self.cfInt(Self.readProp(svc, Self.kDesignCapacity))
                ?? 0
            if design > 0 { cachedDesignCapacity = design }
            snap.designCapacityMah = design
        }

        if let designCycles = cachedDesignCycleCount {
            snap.designCycleCount = designCycles
            snap.designCycleCountReported = cachedDesignCycleCountReported
        } else {
            if let dc = Self.cfInt(Self.readProp(svc, Self.kDesignCycleCount9C)), dc > 0 {
                cachedDesignCycleCount = dc
                cachedDesignCycleCountReported = true
                snap.designCycleCount = dc
                snap.designCycleCountReported = true
            } else {
                cachedDesignCycleCount = 1000
                cachedDesignCycleCountReported = false
                snap.designCycleCount = 1000
                snap.designCycleCountReported = false
            }
        }

        snap.cycleCount = Self.cfDictInt(legacyDict, Self.kLegacyCycleCount)
            ?? Self.cfDictInt(batteryDict, Self.kCycleCount)
            ?? 0

        if canReuseBatteryData, let cachedUi = cachedUiSoc, let cachedRaw = cachedRawSoc {
            snap.hasSocReading = true
            snap.isSampleValid = true
            snap.uiSoc = cachedUi
            snap.rawSoc = cachedRaw
            snap.maxCapacityMah = topAppleRawMax ?? cachedRawMaxCapacityMah ?? 0
            snap.currentCapacityMah = topAppleRawCur ?? cachedRawCurrentCapacityMah ?? 0
        } else {
            let resolved = BatteryReader.resolveCapacities(
                legacyCurrent: rawCurCap,
                legacyCapacity: rawMaxCap,
                topAppleRawCurrent: topAppleRawCur,
                topAppleRawMax: topAppleRawMax,
                topNominalChargeCapacity: topNominalCap,
                batteryDataAppleRawCurrent: bdAppleRawCur,
                batteryDataAppleRawMax: bdAppleRawMax,
                batteryDataUISoc: bdUiSoc,
                batteryDataRawSoc: bdRawSoc
            )
            snap.currentCapacityMah = resolved.currentCapacityMah
            snap.maxCapacityMah = resolved.maxCapacityMah
            if let uiSoc = resolved.uiSoc {
                snap.hasSocReading = true
                snap.isSampleValid = true
                snap.uiSoc = uiSoc
                snap.rawSoc = resolved.rawSoc ?? uiSoc
                if legacyDict != nil && batteryDict != nil {
                    lastLegacyCurrent = rawCurCap
                    lastLegacyCapacity = rawMaxCap
                    lastLegacyFlags = legacyFlags
                    cachedUiSoc = snap.uiSoc
                    cachedRawSoc = snap.rawSoc
                    cachedRawMaxCapacityMah = snap.maxCapacityMah > 0 ? snap.maxCapacityMah : nil
                    cachedRawCurrentCapacityMah = snap.currentCapacityMah > 0 ? snap.currentCapacityMah : nil
                    cachedBatteryDataSysPower = Self.cfDictDouble(batteryDict, Self.kSystemPower)
                    cachedBatteryDataAdpPower = Self.cfDictDouble(batteryDict, Self.kAdapterPower)
                    lastBatteryDataReadNs = nowNs
                }
            } else {
                snap.hasSocReading = false
                snap.isSampleValid = false
                snap.uiSoc = 0
                snap.rawSoc = 0
            }
        }
        let uiSoc = snap.uiSoc

        if uiSoc >= 98 {
            snap.fullyCharged = Self.cfBool(Self.readProp(svc, Self.kFullyCharged)) ?? false
        } else {
            snap.fullyCharged = false
        }

        if includeExtendedDetails && (!snap.externalConnected || snap.isCharging) {
            if let t = Self.cfInt(Self.readProp(svc, Self.kTimeRemaining)), t >= 0, t < 65535 {
                snap.timeRemainingMin = t
            }
        }

        snap.temperatureRaw = Self.cfInt(Self.readProp(svc, Self.kTemperature))

        if includeExtendedDetails {
            if let bDict = batteryDict,
               let cellsRaw = CFDictionaryGetValue(bDict, Unmanaged.passUnretained(Self.kCellVoltage).toOpaque()) {
                let cfVal = Unmanaged<CFTypeRef>.fromOpaque(cellsRaw).takeUnretainedValue()
                if CFGetTypeID(cfVal) == CFArrayGetTypeID() {
                    let cfArr = unsafeDowncast(cfVal, to: CFArray.self)
                    let count = CFArrayGetCount(cfArr)
                    if count > 0 {
                        var cells: [Int] = []
                        cells.reserveCapacity(count)
                        for i in 0..<count {
                            if let elemPtr = CFArrayGetValueAtIndex(cfArr, i) {
                                let elem = Unmanaged<CFTypeRef>.fromOpaque(elemPtr).takeUnretainedValue()
                                if let mv = Self.cfInt(elem), mv > 0 {
                                    cells.append(mv)
                                }
                            }
                        }
                        snap.ioregCells = cells
                    }
                }
            }

            let ptCF = Self.readProp(svc, Self.kPowerTelemetryData)
            let ptDict: CFDictionary? = (ptCF != nil && CFGetTypeID(ptCF!) == CFDictionaryGetTypeID())
                ? unsafeDowncast(ptCF!, to: CFDictionary.self)
                : nil
            if let sysLoad = Self.cfDictDouble(ptDict, Self.kSystemLoad) {
                snap.systemLoadW = sysLoad / 1000.0
            } else if let sysP = Self.cfDictDouble(batteryDict, Self.kSystemPower) {
                snap.systemLoadW = sysP
            }
            if let sysIn = Self.cfDictDouble(ptDict, Self.kSystemPowerIn) {
                snap.adapterPowerInW = sysIn / 1000.0
            } else if let vIn = Self.cfDictDouble(ptDict, Self.kSystemVoltageIn),
                      let iIn = Self.cfDictDouble(ptDict, Self.kSystemCurrentIn),
                      vIn > 0, iIn > 0 {
                snap.adapterPowerInW = (vIn / 1000.0) * (iIn / 1000.0)
            } else if let adpP = Self.cfDictDouble(batteryDict, Self.kAdapterPower) {
                snap.adapterPowerInW = adpP
            }
        } else {
            if let sysP = Self.cfDictDouble(batteryDict, Self.kSystemPower) ?? cachedBatteryDataSysPower {
                snap.systemLoadW = sysP
            }
            if let adpP = Self.cfDictDouble(batteryDict, Self.kAdapterPower) ?? cachedBatteryDataAdpPower {
                snap.adapterPowerInW = adpP
            }
        }

        if !snap.externalConnected {
            if lastExternalConnected != false {
                cachedAdapterRatedWatts = 0
                cachedAdapterName = "None"
                cachedAdapterVoltageMv = 0
                cachedAdapterCurrentMa = 0
                lastExternalConnected = false
                lastAdapterReadNs = nowNs
            }
        } else {
            let needsAdapterRefresh = (lastExternalConnected != true) || (nowNs &- lastAdapterReadNs >= 15_000_000_000)
            if needsAdapterRefresh {
                let adpCF = Self.readProp(svc, Self.kAdapterDetails)
                let adpDict: CFDictionary? = (adpCF != nil && CFGetTypeID(adpCF!) == CFDictionaryGetTypeID())
                    ? unsafeDowncast(adpCF!, to: CFDictionary.self)
                    : nil
                cachedAdapterRatedWatts = Self.cfDictInt(adpDict, Self.kWatts) ?? 0
                if let name = Self.cfDictString(adpDict, Self.kName), !name.isEmpty {
                    cachedAdapterName = name
                } else if let desc = Self.cfDictString(adpDict, Self.kDescription), !desc.isEmpty {
                    cachedAdapterName = desc
                } else {
                    cachedAdapterName = "None"
                }
                cachedAdapterVoltageMv = Self.cfDictInt(adpDict, Self.kAdapterVoltage) ?? 0
                cachedAdapterCurrentMa = Self.cfDictInt(adpDict, Self.kCurrent) ?? 0
                lastExternalConnected = true
                lastAdapterReadNs = nowNs
            }
        }

        snap.adapterRatedWatts = cachedAdapterRatedWatts
        snap.adapterName = cachedAdapterName
        snap.adapterVoltageMv = cachedAdapterVoltageMv
        snap.adapterCurrentMa = cachedAdapterCurrentMa
        return snap
    }

    func readDiagnosticDump() -> BatteryIORegistryDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        let svc = acquireServiceLocked()
        guard svc != IO_OBJECT_NULL else {
            return BatteryIORegistryDiagnostics(servicePresent: false)
        }
        let legacyCF = Self.readProp(svc, Self.kLegacyBatteryInfo)
        let legacyDict: CFDictionary? = (legacyCF != nil && CFGetTypeID(legacyCF!) == CFDictionaryGetTypeID())
            ? unsafeDowncast(legacyCF!, to: CFDictionary.self)
            : nil
        let batteryCF = Self.readProp(svc, Self.kBatteryData)
        let batteryDict: CFDictionary? = (batteryCF != nil && CFGetTypeID(batteryCF!) == CFDictionaryGetTypeID())
            ? unsafeDowncast(batteryCF!, to: CFDictionary.self)
            : nil
        let ptCF = Self.readProp(svc, Self.kPowerTelemetryData)
        let ptDict: CFDictionary? = (ptCF != nil && CFGetTypeID(ptCF!) == CFDictionaryGetTypeID())
            ? unsafeDowncast(ptCF!, to: CFDictionary.self)
            : nil

        let tempRaw = Self.cfInt(Self.readProp(svc, Self.kTemperature))
        return BatteryIORegistryDiagnostics(
            servicePresent: true,
            legacyCurrent: Self.cfDictInt(legacyDict, Self.kLegacyCurrent),
            legacyCapacity: Self.cfDictInt(legacyDict, Self.kLegacyCapacity),
            topAppleRawCurrentCapacity: Self.cfInt(Self.readProp(svc, Self.kAppleRawCurrentCapacity)),
            topAppleRawMaxCapacity: Self.cfInt(Self.readProp(svc, Self.kAppleRawMaxCapacity)),
            topNominalChargeCapacity: Self.cfInt(Self.readProp(svc, Self.kNominalChargeCapacity)),
            topDesignCapacity: Self.cfInt(Self.readProp(svc, Self.kDesignCapacity)),
            hasBatteryData: batteryDict != nil,
            batteryDataAppleRawMaxCapacity: Self.cfDictInt(batteryDict, Self.kAppleRawMaxCapacity),
            batteryDataAppleRawCurrentCapacity: Self.cfDictInt(batteryDict, Self.kAppleRawCurrentCapacity),
            batteryDataDesignCapacity: Self.cfDictInt(batteryDict, Self.kDesignCapacity),
            batteryDataUISoc: Self.cfDictInt(batteryDict, Self.kUISoc),
            batteryDataRawSoc: Self.cfDictInt(batteryDict, Self.kStateOfCharge),
            hasPowerTelemetryData: ptDict != nil,
            temperatureRaw: tempRaw,
            temperatureDeciKelvinC: tempRaw.map { Double($0) / 10.0 - 273.15 },
            temperatureCentiCelsiusC: tempRaw.map { Double($0) / 100.0 }
        )
    }

    private static func cfInt(_ ref: CFTypeRef?) -> Int? {
        guard let ref else { return nil }
        let tid = CFGetTypeID(ref)
        if tid == CFNumberGetTypeID() {
            var val: Int64 = 0
            if CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .sInt64Type, &val) {
                return Int(val)
            }
        } else if tid == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeDowncast(ref, to: CFBoolean.self)) ? 1 : 0
        }
        return nil
    }

    private static func cfSignedInt(_ ref: CFTypeRef?) -> Int? {
        guard let ref, CFGetTypeID(ref) == CFNumberGetTypeID() else { return nil }
        var val: Int64 = 0
        let num = unsafeDowncast(ref, to: CFNumber.self)
        if CFNumberGetValue(num, .sInt64Type, &val) {
            return Int(val)
        }
        return Int(Int64(bitPattern: (num as NSNumber).uint64Value))
    }

    private static func cfDouble(_ ref: CFTypeRef?) -> Double? {
        guard let ref, CFGetTypeID(ref) == CFNumberGetTypeID() else { return nil }
        var val: Double = 0
        if CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .float64Type, &val), val.isFinite {
            return val
        }
        return nil
    }

    private static func cfBool(_ ref: CFTypeRef?) -> Bool? {
        guard let ref else { return nil }
        let tid = CFGetTypeID(ref)
        if tid == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeDowncast(ref, to: CFBoolean.self))
        }
        if tid == CFNumberGetTypeID() {
            var val: Int64 = 0
            if CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .sInt64Type, &val) {
                return val != 0
            }
        }
        return nil
    }

    private static func cfDictValue(_ dict: CFDictionary?, _ key: CFString) -> CFTypeRef? {
        guard let dict,
              let ptr = CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque()) else {
            return nil
        }
        return Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
    }

    private static func cfDictInt(_ dict: CFDictionary?, _ key: CFString) -> Int? {
        cfInt(cfDictValue(dict, key))
    }

    private static func cfDictSignedInt(_ dict: CFDictionary?, _ key: CFString) -> Int? {
        cfSignedInt(cfDictValue(dict, key))
    }

    private static func cfDictDouble(_ dict: CFDictionary?, _ key: CFString) -> Double? {
        cfDouble(cfDictValue(dict, key))
    }

    private static func cfDictString(_ dict: CFDictionary?, _ key: CFString) -> String? {
        guard let ref = cfDictValue(dict, key), CFGetTypeID(ref) == CFStringGetTypeID() else {
            return nil
        }
        return (unsafeDowncast(ref, to: CFString.self) as String)
    }
}
