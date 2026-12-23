import Foundation

public struct BatteryTelemetry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var isSampleValid: Bool
    public var hasSocReading: Bool
    public var uiSoc: Int
    public var rawSoc: Int
    public var currentCapacityMah: Int
    public var maxCapacityMah: Int
    public var designCapacityMah: Int
    public var healthPercent: Double
    public var cycleCount: Int
    public var designCycleCount: Int
    public var designCycleCountReported: Bool
    public var voltageMv: Int
    public var amperageMa: Int
    /// Positive = charging into battery, Negative = discharging from battery, ~0 = not charging/idle.
    public var batteryPowerWatts: Double
    public var systemPowerWatts: Double
    public var adapterPowerWatts: Double
    public var adapterRatedWatts: Int
    public var adapterName: String
    public var adapterVoltageMv: Int
    public var adapterCurrentMa: Int
    public var cellVoltagesMv: [Int]
    public var cellDeltaMv: Int
    public var cellSourceIsSMC: Bool
    public var temperatureC: Double
    public var hasTemperatureReading: Bool
    public var temperatureIsFresh: Bool
    public var thermistorTempsC: [String: Double]
    public var externalConnected: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var timeRemainingMin: Int?
    public var smcBclm: Int?
    public var smcCh0j: Int?
    public var smcBclmFresh: Bool
    public var smcCh0jFresh: Bool
    public var smcChargingInhibited: Bool?
    public var smcFirmwareUpper: Int?
    public var smcFirmwareLower: Int?

    public init(
        timestamp: Date = Date(),
        isSampleValid: Bool = true,
        hasSocReading: Bool = true,
        uiSoc: Int = 0,
        rawSoc: Int = 0,
        currentCapacityMah: Int = 0,
        maxCapacityMah: Int = 0,
        designCapacityMah: Int = 0,
        healthPercent: Double = 0,
        cycleCount: Int = 0,
        designCycleCount: Int = 1000,
        designCycleCountReported: Bool = true,
        voltageMv: Int = 0,
        amperageMa: Int = 0,
        batteryPowerWatts: Double = 0,
        systemPowerWatts: Double = 0,
        adapterPowerWatts: Double = 0,
        adapterRatedWatts: Int = 0,
        adapterName: String = "None",
        adapterVoltageMv: Int = 0,
        adapterCurrentMa: Int = 0,
        cellVoltagesMv: [Int] = [],
        cellDeltaMv: Int = 0,
        cellSourceIsSMC: Bool = false,
        temperatureC: Double = 0,
        hasTemperatureReading: Bool? = nil,
        temperatureIsFresh: Bool? = nil,
        thermistorTempsC: [String: Double] = [:],
        externalConnected: Bool = false,
        isCharging: Bool = false,
        fullyCharged: Bool = false,
        timeRemainingMin: Int? = nil,
        smcBclm: Int? = nil,
        smcCh0j: Int? = nil,
        smcBclmFresh: Bool = false,
        smcCh0jFresh: Bool = false,
        smcChargingInhibited: Bool? = nil,
        smcFirmwareUpper: Int? = nil,
        smcFirmwareLower: Int? = nil
    ) {
        self.timestamp = timestamp
        self.isSampleValid = isSampleValid
        self.hasSocReading = hasSocReading
        self.uiSoc = uiSoc
        self.rawSoc = rawSoc
        self.currentCapacityMah = currentCapacityMah
        self.maxCapacityMah = maxCapacityMah
        self.designCapacityMah = designCapacityMah
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.designCycleCountReported = designCycleCountReported
        self.voltageMv = voltageMv
        self.amperageMa = amperageMa
        self.batteryPowerWatts = batteryPowerWatts
        self.systemPowerWatts = systemPowerWatts
        self.adapterPowerWatts = adapterPowerWatts
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterName = adapterName
        self.adapterVoltageMv = adapterVoltageMv
        self.adapterCurrentMa = adapterCurrentMa
        self.cellVoltagesMv = cellVoltagesMv
        self.cellDeltaMv = cellDeltaMv
        self.cellSourceIsSMC = cellSourceIsSMC
        self.temperatureC = temperatureC
        let resolvedHasTemp = hasTemperatureReading ?? (temperatureC > 0 || !thermistorTempsC.isEmpty)
        self.hasTemperatureReading = resolvedHasTemp
        self.temperatureIsFresh = temperatureIsFresh ?? resolvedHasTemp
        self.thermistorTempsC = thermistorTempsC
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.timeRemainingMin = timeRemainingMin
        self.smcBclm = smcBclm
        self.smcCh0j = smcCh0j
        self.smcBclmFresh = smcBclmFresh
        self.smcCh0jFresh = smcCh0jFresh
        self.smcChargingInhibited = smcChargingInhibited
        self.smcFirmwareUpper = smcFirmwareUpper
        self.smcFirmwareLower = smcFirmwareLower
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, isSampleValid, hasSocReading, uiSoc, rawSoc
        case currentCapacityMah, maxCapacityMah, designCapacityMah, healthPercent
        case cycleCount, designCycleCount, designCycleCountReported
        case voltageMv, amperageMa, batteryPowerWatts, systemPowerWatts, adapterPowerWatts
        case adapterRatedWatts, adapterName, adapterVoltageMv, adapterCurrentMa
        case cellVoltagesMv, cellDeltaMv, cellSourceIsSMC, temperatureC, hasTemperatureReading, temperatureIsFresh, thermistorTempsC
        case externalConnected, isCharging, fullyCharged, timeRemainingMin, smcBclm, smcCh0j
        case smcBclmFresh, smcCh0jFresh
        case smcChargingInhibited, smcFirmwareUpper, smcFirmwareLower
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.isSampleValid = try c.decodeIfPresent(Bool.self, forKey: .isSampleValid) ?? true
        self.hasSocReading = try c.decodeIfPresent(Bool.self, forKey: .hasSocReading) ?? true
        self.uiSoc = try c.decodeIfPresent(Int.self, forKey: .uiSoc) ?? 0
        self.rawSoc = try c.decodeIfPresent(Int.self, forKey: .rawSoc) ?? 0
        self.currentCapacityMah = try c.decodeIfPresent(Int.self, forKey: .currentCapacityMah) ?? 0
        self.maxCapacityMah = try c.decodeIfPresent(Int.self, forKey: .maxCapacityMah) ?? 0
        self.designCapacityMah = try c.decodeIfPresent(Int.self, forKey: .designCapacityMah) ?? 0
        self.healthPercent = try c.decodeIfPresent(Double.self, forKey: .healthPercent) ?? 0
        self.cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount) ?? 0
        self.designCycleCount = try c.decodeIfPresent(Int.self, forKey: .designCycleCount) ?? 1000
        self.designCycleCountReported = try c.decodeIfPresent(Bool.self, forKey: .designCycleCountReported) ?? true
        self.voltageMv = try c.decodeIfPresent(Int.self, forKey: .voltageMv) ?? 0
        self.amperageMa = try c.decodeIfPresent(Int.self, forKey: .amperageMa) ?? 0
        self.batteryPowerWatts = try c.decodeIfPresent(Double.self, forKey: .batteryPowerWatts) ?? 0
        self.systemPowerWatts = try c.decodeIfPresent(Double.self, forKey: .systemPowerWatts) ?? 0
        self.adapterPowerWatts = try c.decodeIfPresent(Double.self, forKey: .adapterPowerWatts) ?? 0
        self.adapterRatedWatts = try c.decodeIfPresent(Int.self, forKey: .adapterRatedWatts) ?? 0
        self.adapterName = try c.decodeIfPresent(String.self, forKey: .adapterName) ?? "None"
        self.adapterVoltageMv = try c.decodeIfPresent(Int.self, forKey: .adapterVoltageMv) ?? 0
        self.adapterCurrentMa = try c.decodeIfPresent(Int.self, forKey: .adapterCurrentMa) ?? 0
        self.cellVoltagesMv = try c.decodeIfPresent([Int].self, forKey: .cellVoltagesMv) ?? []
        self.cellDeltaMv = try c.decodeIfPresent(Int.self, forKey: .cellDeltaMv) ?? 0
        self.cellSourceIsSMC = try c.decodeIfPresent(Bool.self, forKey: .cellSourceIsSMC) ?? false
        let decodedTemp = try c.decodeIfPresent(Double.self, forKey: .temperatureC) ?? 0
        let decodedThermistors = try c.decodeIfPresent([String: Double].self, forKey: .thermistorTempsC) ?? [:]
        self.temperatureC = decodedTemp
        self.thermistorTempsC = decodedThermistors
        self.hasTemperatureReading = try c.decodeIfPresent(Bool.self, forKey: .hasTemperatureReading)
            ?? (decodedTemp > 0 || !decodedThermistors.isEmpty)
        self.temperatureIsFresh = try c.decodeIfPresent(Bool.self, forKey: .temperatureIsFresh)
            ?? self.hasTemperatureReading
        self.externalConnected = try c.decodeIfPresent(Bool.self, forKey: .externalConnected) ?? false
        self.isCharging = try c.decodeIfPresent(Bool.self, forKey: .isCharging) ?? false
        self.fullyCharged = try c.decodeIfPresent(Bool.self, forKey: .fullyCharged) ?? false
        self.timeRemainingMin = try c.decodeIfPresent(Int.self, forKey: .timeRemainingMin)
        self.smcBclm = try c.decodeIfPresent(Int.self, forKey: .smcBclm)
        self.smcCh0j = try c.decodeIfPresent(Int.self, forKey: .smcCh0j)
        self.smcBclmFresh = try c.decodeIfPresent(Bool.self, forKey: .smcBclmFresh) ?? false
        self.smcCh0jFresh = try c.decodeIfPresent(Bool.self, forKey: .smcCh0jFresh) ?? false
        self.smcChargingInhibited = try c.decodeIfPresent(Bool.self, forKey: .smcChargingInhibited)
        self.smcFirmwareUpper = try c.decodeIfPresent(Int.self, forKey: .smcFirmwareUpper)
        self.smcFirmwareLower = try c.decodeIfPresent(Int.self, forKey: .smcFirmwareLower)
    }
}
