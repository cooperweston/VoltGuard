import Foundation

/// High-performance, zero-reflection UTF-8 JSON serializer and parser for VoltGuard IPC models.
/// Produces and accepts 100% RFC 8259 JSON byte-compatible with Foundation's `JSONEncoder`/`JSONDecoder` (`.iso8601`).
public enum VoltGuardCodec {

    // MARK: - Pre-encoded Static Command Payloads (with trailing newline)

    private static let cmdGetStatusLine = Data("{\"getStatus\":{}}\n".utf8)
    private static let cmdGetMenuBarStatusLine = Data("{\"getMenuBarStatus\":{}}\n".utf8)
    private static let cmdGetMenuBarPowerStatusLine = Data("{\"getMenuBarPowerStatus\":{}}\n".utf8)
    private static let cmdStopDischargeLine = Data("{\"stopDischarge\":{}}\n".utf8)
    private static let cmdStopCalibrationLine = Data("{\"stopCalibration\":{}}\n".utf8)
    private static let cmdResetToDefaultsLine = Data("{\"resetToDefaults\":{}}\n".utf8)
    private static let cmdProbeHardwareLine = Data("{\"probeHardware\":{}}\n".utf8)

    // MARK: - Public Encode API

    public static func encodeCommandLine(_ command: IPCCommand) -> Data {
        switch command {
        case .getStatus:
            return cmdGetStatusLine
        case .getMenuBarStatus:
            return cmdGetMenuBarStatusLine
        case .getMenuBarPowerStatus:
            return cmdGetMenuBarPowerStatusLine
        case .stopDischarge:
            return cmdStopDischargeLine
        case .stopCalibration:
            return cmdStopCalibrationLine
        case .resetToDefaults:
            return cmdResetToDefaultsLine
        case .probeHardware:
            return cmdProbeHardwareLine
        case .setChargeLimit(let v):
            var w = FastJSONWriter(capacity: 48)
            w.appendLiteral("{\"setChargeLimit\":{\"_0\":")
            w.appendInt(v)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .setTopUp(let b):
            return b
                ? Data("{\"setTopUp\":{\"_0\":true}}\n".utf8)
                : Data("{\"setTopUp\":{\"_0\":false}}\n".utf8)
        case .setPauseCharging(let b):
            return b
                ? Data("{\"setPauseCharging\":{\"_0\":true}}\n".utf8)
                : Data("{\"setPauseCharging\":{\"_0\":false}}\n".utf8)
        case .startDischarge(let v):
            var w = FastJSONWriter(capacity: 48)
            w.appendLiteral("{\"startDischarge\":{\"_0\":")
            w.appendInt(v)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .startCalibration(let holdSeconds):
            var w = FastJSONWriter(capacity: 64)
            w.appendLiteral("{\"startCalibration\":{\"holdSeconds\":")
            w.appendInt(holdSeconds)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .updateConfig(let cfg):
            var w = FastJSONWriter(capacity: 640)
            w.appendLiteral("{\"updateConfig\":{\"_0\":")
            w.writeConfig(cfg)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .patchConfig(let patch):
            var w = FastJSONWriter(capacity: 256)
            w.appendLiteral("{\"patchConfig\":{\"_0\":")
            w.writeConfigPatch(patch)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .upsertSchedule(let schedule):
            var w = FastJSONWriter(capacity: 256)
            w.appendLiteral("{\"upsertSchedule\":{\"_0\":")
            w.writeSchedule(schedule)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .toggleSchedule(let id, let enabled):
            var w = FastJSONWriter(capacity: 112)
            w.appendLiteral("{\"toggleSchedule\":{\"id\":")
            w.appendString(id.uuidString)
            w.appendLiteral(",\"enabled\":")
            w.appendBool(enabled)
            w.appendLiteral("}}\n")
            return w.takeData()
        case .deleteSchedule(let id):
            var w = FastJSONWriter(capacity: 96)
            w.appendLiteral("{\"deleteSchedule\":{\"id\":")
            w.appendString(id.uuidString)
            w.appendLiteral("}}\n")
            return w.takeData()
        }
    }

    public static func encodeResponse(_ response: IPCResponse, appendNewline: Bool = false) -> Data {
        var w = FastJSONWriter(capacity: response.status != nil ? 1792 : 160)
        w.writeResponse(response)
        if appendNewline {
            w.appendByte(0x0A)
        }
        return w.takeData()
    }

    public static func encodeStatus(_ status: DaemonStatus) -> Data {
        var w = FastJSONWriter(capacity: 1664)
        w.writeDaemonStatus(status)
        return w.takeData()
    }

    // MARK: - Public Decode API

    public static func decodeCommand(from data: Data) throws -> IPCCommand {
        let count = data.count
        if count >= 14 && count <= 32 {
            let matched: IPCCommand? = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                return FastJSONReader.matchSimpleCommand(base: base, count: count)
            }
            if let matched { return matched }
        }

        if let parsed: IPCCommand = data.withUnsafeBytes({ raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var reader = FastJSONReader(base: base, count: count)
            return reader.parseCommand()
        }) {
            return parsed
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(IPCCommand.self, from: data)
    }

    public static func decodeResponse(from data: Data) throws -> IPCResponse {
        if let parsed: IPCResponse = data.withUnsafeBytes({ raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var reader = FastJSONReader(base: base, count: data.count)
            return reader.parseResponse()
        }) {
            return parsed
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(IPCResponse.self, from: data)
    }

    public static func decodeStatus(from data: Data) throws -> DaemonStatus {
        if let parsed: DaemonStatus = data.withUnsafeBytes({ raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var reader = FastJSONReader(base: base, count: data.count)
            return reader.parseStatusStandalone()
        }) {
            return parsed
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DaemonStatus.self, from: data)
    }

    // MARK: - Fast ISO-8601 Date Helpers

    public static func makeFastDateEncodingStrategy() -> JSONEncoder.DateEncodingStrategy {
        .custom { date, encoder in
            var container = encoder.singleValueContainer()
            var w = FastJSONWriter(capacity: 24)
            w.appendISO8601UTCBytes(date)
            let data = w.takeData()
            try container.encode(String(decoding: data, as: UTF8.self))
        }
    }

    public static func makeFastDateDecodingStrategy() -> JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            if let d = parseISO8601String(str) {
                return d
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(str)"
            )
        }
    }

    public static func parseISO8601String(_ string: String) -> Date? {
        var copy = string
        return copy.withUTF8 { buf in
            guard let base = buf.baseAddress else { return nil }
            return FastJSONReader.parseISO8601Bytes(base: base, start: 0, end: buf.count)
        }
    }
}

// MARK: - Zero-Copy Raw-Pointer UTF-8 JSON Writer

private struct FastJSONWriter {
    private var ptr: UnsafeMutablePointer<UInt8>
    private var count: Int
    private var capacity: Int

    init(capacity: Int) {
        let cap = max(64, capacity)
        self.ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        self.count = 0
        self.capacity = cap
    }

    /// Transfers ownership of the heap buffer directly to `Data` with ZERO memcpy.
    consuming func takeData() -> Data {
        let rawPtr = UnsafeMutableRawPointer(ptr)
        let finalCount = count
        return Data(bytesNoCopy: rawPtr, count: finalCount, deallocator: .custom { p, _ in
            p.deallocate()
        })
    }

    @inline(__always)
    private mutating func ensureCapacity(_ extra: Int) {
        let needed = count &+ extra
        if needed <= capacity { return }
        grow(to: needed)
    }

    @inline(never)
    private mutating func grow(to needed: Int) {
        var newCap = capacity * 2
        while newCap < needed { newCap *= 2 }
        let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
        memcpy(newPtr, ptr, count)
        ptr.deallocate()
        ptr = newPtr
        capacity = newCap
    }

    @inline(__always)
    mutating func appendByte(_ b: UInt8) {
        ensureCapacity(1)
        ptr[count] = b
        count &+= 1
    }

    @inline(__always)
    mutating func appendLiteral(_ s: StaticString) {
        let len = s.utf8CodeUnitCount
        ensureCapacity(len)
        memcpy(ptr.advanced(by: count), s.utf8Start, len)
        count &+= len
    }

    @inline(__always)
    mutating func appendBool(_ v: Bool) {
        if v {
            appendLiteral("true")
        } else {
            appendLiteral("false")
        }
    }

    @inline(__always)
    mutating func appendInt(_ value: Int) {
        appendInt64(Int64(value))
    }

    @inline(__always)
    mutating func appendUInt64(_ value: UInt64) {
        ensureCapacity(21)
        if value == 0 {
            ptr[count] = 0x30
            count &+= 1
            return
        }
        var u = value
        let start = count
        while u >= 10 {
            let q = u / 10
            let r = u &- q &* 10
            ptr[count] = UInt8(0x30 &+ r)
            count &+= 1
            u = q
        }
        ptr[count] = UInt8(0x30 &+ u)
        count &+= 1
        var lo = start
        var hi = count &- 1
        while lo < hi {
            let tmp = ptr[lo]
            ptr[lo] = ptr[hi]
            ptr[hi] = tmp
            lo &+= 1
            hi &-= 1
        }
    }

    @inline(__always)
    mutating func appendInt32(_ value: Int32) {
        appendInt64(Int64(value))
    }

    @inline(__always)
    mutating func appendInt64(_ value: Int64) {
        ensureCapacity(21)
        if value == 0 {
            ptr[count] = 0x30
            count &+= 1
            return
        }
        var u: UInt64
        if value < 0 {
            ptr[count] = 0x2D
            count &+= 1
            u = UInt64(bitPattern: 0 &- value)
        } else {
            u = UInt64(value)
        }

        // Fast two-digit table / reverse write directly into destination buffer
        let start = count
        while u >= 10 {
            let q = u / 10
            let r = u &- q &* 10
            ptr[count] = UInt8(0x30 &+ r)
            count &+= 1
            u = q
        }
        ptr[count] = UInt8(0x30 &+ u)
        count &+= 1

        // Reverse written digits in-place
        var lo = start
        var hi = count &- 1
        while lo < hi {
            let tmp = ptr[lo]
            ptr[lo] = ptr[hi]
            ptr[hi] = tmp
            lo &+= 1
            hi &-= 1
        }
    }

    @inline(__always)
    mutating func appendDouble(_ value: Double) {
        guard value.isFinite else {
            appendByte(0x30)
            return
        }
        if value == 0.0 {
            appendByte(0x30)
            return
        }
        let rounded = value.rounded(.towardZero)
        if rounded == value && value >= -9_007_199_254_740_992.0 && value <= 9_007_199_254_740_992.0 {
            appendInt64(Int64(rounded))
            return
        }
        // Fast exact path for common 1..4 decimal values (temperatures, watts, percentages)
        let scaled4 = (value * 10_000.0).rounded()
        if abs(scaled4) < 1e14 && (scaled4 / 10_000.0) == value {
            appendFixedScaled4(Int64(scaled4))
            return
        }
        // General IEEE-754 shortest representation
        var s = value.description
        s.withUTF8 { utf8 in
            let len = utf8.count
            ensureCapacity(len)
            if let src = utf8.baseAddress {
                memcpy(ptr.advanced(by: count), src, len)
                count &+= len
            }
        }
    }

    private mutating func appendFixedScaled4(_ scaled: Int64) {
        var mag: UInt64
        if scaled < 0 {
            appendByte(0x2D)
            mag = UInt64(bitPattern: 0 &- scaled)
        } else {
            mag = UInt64(scaled)
        }
        let divisor: UInt64 = 10_000
        let whole = mag / divisor
        var frac = mag % divisor
        appendInt64(Int64(whole))
        if frac == 0 { return }
        appendByte(0x2E) // '.'
        ensureCapacity(4)
        let d0 = UInt8(0x30 &+ (frac / 1000))
        frac %= 1000
        let d1 = UInt8(0x30 &+ (frac / 100))
        frac %= 100
        let d2 = UInt8(0x30 &+ (frac / 10))
        let d3 = UInt8(0x30 &+ (frac % 10))
        ptr[count] = d0; count &+= 1
        if d1 != 0x30 || d2 != 0x30 || d3 != 0x30 {
            ptr[count] = d1; count &+= 1
            if d2 != 0x30 || d3 != 0x30 {
                ptr[count] = d2; count &+= 1
                if d3 != 0x30 {
                    ptr[count] = d3; count &+= 1
                }
            }
        }
    }

    @inline(__always)
    mutating func appendString(_ value: String) {
        var copy = value
        copy.withUTF8 { utf8 in
            let len = utf8.count
            guard let src = utf8.baseAddress else {
                appendLiteral("\"\"")
                return
            }
            var needsEscape = false
            for i in 0..<len {
                let b = src[i]
                if b == 0x22 || b == 0x5C || b < 0x20 {
                    needsEscape = true
                    break
                }
            }
            if !needsEscape {
                ensureCapacity(len &+ 2)
                ptr[count] = 0x22
                memcpy(ptr.advanced(by: count &+ 1), src, len)
                ptr[count &+ 1 &+ len] = 0x22
                count &+= len &+ 2
            } else {
                appendEscapedString(src: src, len: len)
            }
        }
    }

    @inline(never)
    private mutating func appendEscapedString(src: UnsafePointer<UInt8>, len: Int) {
        ensureCapacity(len * 2 + 2)
        ptr[count] = 0x22
        count &+= 1
        for i in 0..<len {
            let b = src[i]
            ensureCapacity(6)
            switch b {
            case 0x22:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x22; count &+= 2
            case 0x5C:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x5C; count &+= 2
            case 0x08:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x62; count &+= 2
            case 0x0C:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x66; count &+= 2
            case 0x0A:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x6E; count &+= 2
            case 0x0D:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x72; count &+= 2
            case 0x09:
                ptr[count] = 0x5C; ptr[count &+ 1] = 0x74; count &+= 2
            case 0x00..<0x20:
                appendLiteral("\\u00")
                let hex: StaticString = "0123456789abcdef"
                ptr[count] = hex.utf8Start[Int(b >> 4)]
                ptr[count &+ 1] = hex.utf8Start[Int(b & 0x0F)]
                count &+= 2
            default:
                ptr[count] = b; count &+= 1
            }
        }
        ensureCapacity(1)
        ptr[count] = 0x22
        count &+= 1
    }

    @inline(__always)
    mutating func appendISO8601UTCBytes(_ date: Date) {
        ensureCapacity(20)
        let rawInterval = date.timeIntervalSince1970
        let clampedInterval: Double
        if rawInterval.isFinite {
            // Clamp to [0000-01-01T00:00:00Z, 9999-12-31T23:59:59Z]
            clampedInterval = max(-62_167_219_200.0, min(253_402_300_799.0, rawInterval))
        } else {
            clampedInterval = 0
        }
        let sec = Int64(floor(clampedInterval))
        var days = sec / 86_400
        var rem = sec % 86_400
        if rem < 0 {
            rem += 86_400
            days -= 1
        }
        let hour = Int(rem / 3600)
        let minute = Int((rem % 3600) / 60)
        let second = Int(rem % 60)

        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        let year = max(0, min(9999, Int(y + (month <= 2 ? 1 : 0))))

        let p = ptr.advanced(by: count)
        p[0] = UInt8(0x30 + (year / 1000) % 10)
        p[1] = UInt8(0x30 + (year / 100) % 10)
        p[2] = UInt8(0x30 + (year / 10) % 10)
        p[3] = UInt8(0x30 + year % 10)
        p[4] = 0x2D
        p[5] = UInt8(0x30 + (month / 10) % 10)
        p[6] = UInt8(0x30 + month % 10)
        p[7] = 0x2D
        p[8] = UInt8(0x30 + (day / 10) % 10)
        p[9] = UInt8(0x30 + day % 10)
        p[10] = 0x54
        p[11] = UInt8(0x30 + (hour / 10) % 10)
        p[12] = UInt8(0x30 + hour % 10)
        p[13] = 0x3A
        p[14] = UInt8(0x30 + (minute / 10) % 10)
        p[15] = UInt8(0x30 + minute % 10)
        p[16] = 0x3A
        p[17] = UInt8(0x30 + (second / 10) % 10)
        p[18] = UInt8(0x30 + second % 10)
        p[19] = 0x5A
        count &+= 20
    }

    @inline(__always)
    mutating func appendISO8601DateString(_ date: Date) {
        ensureCapacity(22)
        ptr[count] = 0x22
        count &+= 1
        appendISO8601UTCBytes(date)
        ptr[count] = 0x22
        count &+= 1
    }

    // MARK: - Domain Writers

    mutating func writeResponse(_ r: IPCResponse) {
        appendLiteral("{\"ok\":")
        appendBool(r.ok)
        if let err = r.error {
            appendLiteral(",\"error\":")
            appendString(err)
        }
        if let status = r.status {
            appendLiteral(",\"status\":")
            writeDaemonStatus(status)
        }
        if let msg = r.message {
            appendLiteral(",\"message\":")
            appendString(msg)
        }
        appendByte(0x7D)
    }

    mutating func writeDaemonStatus(_ s: DaemonStatus) {
        appendLiteral("{\"daemonVersion\":")
        appendString(s.daemonVersion)
        appendLiteral(",\"daemonPid\":")
        appendInt32(s.daemonPid)
        appendLiteral(",\"uptimeSeconds\":")
        appendInt(s.uptimeSeconds)
        appendLiteral(",\"configRevision\":")
        appendUInt64(s.configRevision)
        appendLiteral(",\"telemetry\":")
        writeTelemetry(s.telemetry)
        appendLiteral(",\"config\":")
        writeConfig(s.config)
        appendLiteral(",\"mode\":")
        appendString(s.mode.rawValue)
        appendLiteral(",\"targetBclm\":")
        appendInt(s.targetBclm)
        if let applied = s.lastAppliedBclm {
            appendLiteral(",\"lastAppliedBclm\":")
            appendInt(applied)
        }
        if let hwErr = s.lastHardwareError {
            appendLiteral(",\"lastHardwareError\":")
            appendString(hwErr)
        }
        if let persistErr = s.lastPersistenceError {
            appendLiteral(",\"lastPersistenceError\":")
            appendString(persistErr)
        }
        if let verified = s.lastHardwareVerifiedAt {
            appendLiteral(",\"lastHardwareVerifiedAt\":")
            appendISO8601DateString(verified)
        }
        appendLiteral(",\"sailingHolding\":")
        appendBool(s.sailingHolding)
        appendLiteral(",\"heatPaused\":")
        appendBool(s.heatPaused)
        appendLiteral(",\"ch0jCapability\":")
        appendString(s.ch0jCapability.rawValue)
        appendLiteral(",\"ch0jActive\":")
        appendBool(s.ch0jActive)
        appendLiteral(",\"statusNote\":")
        appendString(s.statusNote)
        appendLiteral(",\"lastCalibrationOutcome\":")
        appendString(s.lastCalibrationOutcome.rawValue)
        if let ended = s.lastCalibrationEndedAt {
            appendLiteral(",\"lastCalibrationEndedAt\":")
            appendISO8601DateString(ended)
        }
        if !s.lastFiredScheduleOccurrences.isEmpty {
            appendLiteral(",\"lastFiredScheduleOccurrences\":{")
            var firstOcc = true
            for (k, v) in s.lastFiredScheduleOccurrences {
                if !firstOcc { appendByte(0x2C) }
                firstOcc = false
                appendString(k)
                appendByte(0x3A)
                appendString(v)
            }
            appendByte(0x7D)
        }
        appendLiteral(",\"estimatedCyclesSaved\":")
        appendDouble(s.estimatedCyclesSaved)
        appendLiteral(",\"protectedHoursOnAC\":")
        appendDouble(s.protectedHoursOnAC)
        if let since = s.savingsTrackingSince {
            appendLiteral(",\"savingsTrackingSince\":")
            appendISO8601DateString(since)
        }
        appendLiteral(",\"chargeControlBackend\":")
        appendString(s.chargeControlBackend.rawValue)
        if let cutoffKey = s.adapterCutoffKey {
            appendLiteral(",\"adapterCutoffKey\":")
            appendString(cutoffKey.rawValue)
        }
        appendLiteral(",\"chargingInhibited\":")
        appendBool(s.chargingInhibited)
        appendLiteral(",\"supportedNativeLimits\":[")
        let nativeLimits = s.supportedNativeLimits
        for i in 0..<nativeLimits.count {
            if i > 0 { appendByte(0x2C) }
            appendInt(nativeLimits[i])
        }
        appendLiteral("]}")
    }

    mutating func writeTelemetry(_ t: BatteryTelemetry) {
        appendLiteral("{\"timestamp\":")
        appendISO8601DateString(t.timestamp)
        appendLiteral(",\"isSampleValid\":")
        appendBool(t.isSampleValid)
        appendLiteral(",\"hasSocReading\":")
        appendBool(t.hasSocReading)
        appendLiteral(",\"uiSoc\":")
        appendInt(t.uiSoc)
        appendLiteral(",\"rawSoc\":")
        appendInt(t.rawSoc)
        appendLiteral(",\"currentCapacityMah\":")
        appendInt(t.currentCapacityMah)
        appendLiteral(",\"maxCapacityMah\":")
        appendInt(t.maxCapacityMah)
        appendLiteral(",\"designCapacityMah\":")
        appendInt(t.designCapacityMah)
        appendLiteral(",\"healthPercent\":")
        appendDouble(t.healthPercent)
        appendLiteral(",\"cycleCount\":")
        appendInt(t.cycleCount)
        appendLiteral(",\"designCycleCount\":")
        appendInt(t.designCycleCount)
        appendLiteral(",\"designCycleCountReported\":")
        appendBool(t.designCycleCountReported)
        appendLiteral(",\"voltageMv\":")
        appendInt(t.voltageMv)
        appendLiteral(",\"amperageMa\":")
        appendInt(t.amperageMa)
        appendLiteral(",\"batteryPowerWatts\":")
        appendDouble(t.batteryPowerWatts)
        appendLiteral(",\"systemPowerWatts\":")
        appendDouble(t.systemPowerWatts)
        appendLiteral(",\"adapterPowerWatts\":")
        appendDouble(t.adapterPowerWatts)
        appendLiteral(",\"adapterRatedWatts\":")
        appendInt(t.adapterRatedWatts)
        appendLiteral(",\"adapterName\":")
        appendString(t.adapterName)
        appendLiteral(",\"adapterVoltageMv\":")
        appendInt(t.adapterVoltageMv)
        appendLiteral(",\"adapterCurrentMa\":")
        appendInt(t.adapterCurrentMa)
        appendLiteral(",\"cellVoltagesMv\":[")
        let cells = t.cellVoltagesMv
        for i in 0..<cells.count {
            if i > 0 { appendByte(0x2C) }
            appendInt(cells[i])
        }
        appendLiteral("],\"cellDeltaMv\":")
        appendInt(t.cellDeltaMv)
        appendLiteral(",\"cellSourceIsSMC\":")
        appendBool(t.cellSourceIsSMC)
        appendLiteral(",\"temperatureC\":")
        appendDouble(t.temperatureC)
        appendLiteral(",\"hasTemperatureReading\":")
        appendBool(t.hasTemperatureReading)
        appendLiteral(",\"temperatureIsFresh\":")
        appendBool(t.temperatureIsFresh)
        appendLiteral(",\"thermistorTempsC\":{")
        var firstT = true
        for (k, v) in t.thermistorTempsC {
            if !firstT { appendByte(0x2C) }
            firstT = false
            appendString(k)
            appendByte(0x3A)
            appendDouble(v)
        }
        appendLiteral("},\"externalConnected\":")
        appendBool(t.externalConnected)
        appendLiteral(",\"isCharging\":")
        appendBool(t.isCharging)
        appendLiteral(",\"fullyCharged\":")
        appendBool(t.fullyCharged)
        if let rem = t.timeRemainingMin {
            appendLiteral(",\"timeRemainingMin\":")
            appendInt(rem)
        }
        if let bclm = t.smcBclm {
            appendLiteral(",\"smcBclm\":")
            appendInt(bclm)
        }
        if let ch0j = t.smcCh0j {
            appendLiteral(",\"smcCh0j\":")
            appendInt(ch0j)
        }
        appendLiteral(",\"smcBclmFresh\":")
        appendBool(t.smcBclmFresh)
        appendLiteral(",\"smcCh0jFresh\":")
        appendBool(t.smcCh0jFresh)
        if let inhibited = t.smcChargingInhibited {
            appendLiteral(",\"smcChargingInhibited\":")
            appendBool(inhibited)
        }
        if let fwUpper = t.smcFirmwareUpper {
            appendLiteral(",\"smcFirmwareUpper\":")
            appendInt(fwUpper)
        }
        if let fwLower = t.smcFirmwareLower {
            appendLiteral(",\"smcFirmwareLower\":")
            appendInt(fwLower)
        }
        appendByte(0x7D)
    }

    mutating func writeConfig(_ c: VoltGuardConfig) {
        appendLiteral("{\"enabled\":")
        appendBool(c.enabled)
        appendLiteral(",\"chargeLimitUI\":")
        appendInt(c.chargeLimitUI)
        appendLiteral(",\"hardwareOffset\":")
        appendInt(c.hardwareOffset)
        appendLiteral(",\"sailingModeEnabled\":")
        appendBool(c.sailingModeEnabled)
        appendLiteral(",\"sailingDifference\":")
        appendInt(c.sailingDifference)
        if let lower = c.sailingLowerBoundUI {
            appendLiteral(",\"sailingLowerBoundUI\":")
            appendInt(lower)
        }
        appendLiteral(",\"heatProtectionEnabled\":")
        appendBool(c.heatProtectionEnabled)
        appendLiteral(",\"heatProtectionMaxTempC\":")
        appendDouble(c.heatProtectionMaxTempC)
        appendLiteral(",\"heatProtectionResumeTempC\":")
        appendDouble(c.heatProtectionResumeTempC)
        appendLiteral(",\"topUpActive\":")
        appendBool(c.topUpActive)
        appendLiteral(",\"topUpAutoRevertMinutes\":")
        appendInt(c.topUpAutoRevertMinutes)
        appendLiteral(",\"pauseChargingActive\":")
        appendBool(c.pauseChargingActive)
        if let d = c.dischargeTargetUI {
            appendLiteral(",\"dischargeTargetUI\":")
            appendInt(d)
        }
        appendLiteral(",\"calibration\":")
        writeCalibration(c.calibration)
        appendLiteral(",\"schedules\":[")
        for i in 0..<c.schedules.count {
            if i > 0 { appendByte(0x2C) }
            writeSchedule(c.schedules[i])
        }
        appendLiteral("],\"enforceOnSleepWake\":")
        appendBool(c.enforceOnSleepWake)
        appendLiteral(",\"preventSleepDuringActiveOps\":")
        appendBool(c.preventSleepDuringActiveOps)
        appendByte(0x7D)
    }

    mutating func writeCalibration(_ cal: CalibrationState) {
        appendLiteral("{\"phase\":")
        appendString(cal.phase.rawValue)
        if let started = cal.phaseStartedAt {
            appendLiteral(",\"phaseStartedAt\":")
            appendISO8601DateString(started)
        }
        appendLiteral(",\"holdDurationSeconds\":")
        appendInt(cal.holdDurationSeconds)
        appendLiteral(",\"holdAccumulatedSeconds\":")
        appendDouble(cal.holdAccumulatedSeconds)
        if let lastTick = cal.lastHoldTickAt {
            appendLiteral(",\"lastHoldTickAt\":")
            appendISO8601DateString(lastTick)
        }
        appendLiteral(",\"needsManualUnplug\":")
        appendBool(cal.needsManualUnplug)
        appendLiteral(",\"needsManualPlugIn\":")
        appendBool(cal.needsManualPlugIn)
        appendByte(0x7D)
    }

    mutating func writeConfigPatch(_ p: ConfigPatch) {
        appendByte(0x7B)
        var first = true
        @inline(__always) func sep() {
            if !first { appendByte(0x2C) }
            first = false
        }
        if let v = p.expectedRevision { sep(); appendLiteral("\"expectedRevision\":"); appendUInt64(v) }
        if let v = p.enabled { sep(); appendLiteral("\"enabled\":"); appendBool(v) }
        if let v = p.chargeLimitUI { sep(); appendLiteral("\"chargeLimitUI\":"); appendInt(v) }
        if let v = p.hardwareOffset { sep(); appendLiteral("\"hardwareOffset\":"); appendInt(v) }
        if let v = p.sailingModeEnabled { sep(); appendLiteral("\"sailingModeEnabled\":"); appendBool(v) }
        if let v = p.sailingDifference { sep(); appendLiteral("\"sailingDifference\":"); appendInt(v) }
        if let v = p.sailingLowerBoundUI { sep(); appendLiteral("\"sailingLowerBoundUI\":"); appendInt(v) }
        if let v = p.heatProtectionEnabled { sep(); appendLiteral("\"heatProtectionEnabled\":"); appendBool(v) }
        if let v = p.heatProtectionMaxTempC { sep(); appendLiteral("\"heatProtectionMaxTempC\":"); appendDouble(v) }
        if let v = p.heatProtectionResumeTempC { sep(); appendLiteral("\"heatProtectionResumeTempC\":"); appendDouble(v) }
        if let v = p.topUpAutoRevertMinutes { sep(); appendLiteral("\"topUpAutoRevertMinutes\":"); appendInt(v) }
        if let v = p.enforceOnSleepWake { sep(); appendLiteral("\"enforceOnSleepWake\":"); appendBool(v) }
        if let v = p.preventSleepDuringActiveOps { sep(); appendLiteral("\"preventSleepDuringActiveOps\":"); appendBool(v) }
        appendByte(0x7D)
    }

    mutating func writeSchedule(_ sc: ChargeSchedule) {
        appendLiteral("{\"id\":")
        appendString(sc.id.uuidString)
        appendLiteral(",\"name\":")
        appendString(sc.name)
        appendLiteral(",\"enabled\":")
        appendBool(sc.enabled)
        appendLiteral(",\"weekdays\":[")
        for i in 0..<sc.weekdays.count {
            if i > 0 { appendByte(0x2C) }
            appendInt(sc.weekdays[i])
        }
        appendLiteral("],\"hour\":")
        appendInt(sc.hour)
        appendLiteral(",\"minute\":")
        appendInt(sc.minute)
        appendLiteral(",\"action\":")
        appendString(sc.action.rawValue)
        if let lim = sc.limitValue {
            appendLiteral(",\"limitValue\":")
            appendInt(lim)
        }
        if let hold = sc.holdDurationSeconds {
            appendLiteral(",\"holdDurationSeconds\":")
            appendInt(hold)
        }
        appendByte(0x7D)
    }
}

// MARK: - Zero-Copy Raw-Pointer UTF-8 JSON Reader

private struct FastJSONReader {
    let base: UnsafePointer<UInt8>
    let count: Int
    var pos: Int = 0

    private static let epochZero = Date(timeIntervalSinceReferenceDate: 0)

    init(base: UnsafePointer<UInt8>, count: Int) {
        self.base = base
        self.count = count
    }

    @inline(__always)
    static func bytesEqual(_ base: UnsafePointer<UInt8>, _ count: Int, _ s: StaticString) -> Bool {
        count == s.utf8CodeUnitCount && memcmp(base, s.utf8Start, count) == 0
    }

    static func matchSimpleCommand(base: UnsafePointer<UInt8>, count: Int) -> IPCCommand? {
        switch count {
        case 16:
            if bytesEqual(base, 16, "{\"getStatus\":{}}") { return .getStatus }
        case 20:
            if bytesEqual(base, 20, "{\"stopDischarge\":{}}") { return .stopDischarge }
            if bytesEqual(base, 20, "{\"probeHardware\":{}}") { return .probeHardware }
        case 22:
            if bytesEqual(base, 22, "{\"stopCalibration\":{}}") { return .stopCalibration }
            if bytesEqual(base, 22, "{\"resetToDefaults\":{}}") { return .resetToDefaults }
        case 23:
            if bytesEqual(base, 23, "{\"getMenuBarStatus\":{}}") { return .getMenuBarStatus }
        case 28:
            if bytesEqual(base, 28, "{\"getMenuBarPowerStatus\":{}}") { return .getMenuBarPowerStatus }
        default:
            break
        }
        return nil
    }

    @inline(__always)
    private mutating func skipWS() {
        while pos < count {
            let c = base[pos]
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                pos &+= 1
            } else {
                return
            }
        }
    }

    @inline(__always)
    private mutating func consume(_ byte: UInt8) -> Bool {
        if pos < count && base[pos] == byte {
            pos &+= 1
            return true
        }
        skipWS()
        if pos < count && base[pos] == byte {
            pos &+= 1
            return true
        }
        return false
    }

    @inline(__always)
    private func sliceEquals(_ start: Int, _ len: Int, _ target: StaticString) -> Bool {
        len == target.utf8CodeUnitCount && memcmp(base.advanced(by: start), target.utf8Start, len) == 0
    }

    @inline(__always)
    private mutating func readRawKeySlice() -> (start: Int, len: Int)? {
        if pos >= count || base[pos] != 0x22 {
            skipWS()
            guard pos < count && base[pos] == 0x22 else { return nil }
        }
        pos &+= 1
        let start = pos
        while pos < count {
            let c = base[pos]
            if c == 0x22 {
                let len = pos &- start
                pos &+= 1
                return (start, len)
            }
            if c == 0x5C {
                return nil
            }
            pos &+= 1
        }
        return nil
    }

    @inline(__always)
    private mutating func readString() -> String? {
        if pos >= count || base[pos] != 0x22 {
            skipWS()
            guard pos < count && base[pos] == 0x22 else { return nil }
        }
        pos &+= 1
        let start = pos
        var hasEscape = false
        var hasNonASCII = false
        while pos < count {
            let c = base[pos]
            if c == 0x22 {
                let len = pos &- start
                pos &+= 1
                if !hasEscape {
                    let slice = UnsafeBufferPointer(start: base.advanced(by: start), count: len)
                    if !hasNonASCII {
                        return String(decoding: slice, as: UTF8.self)
                    }
                    return String(bytes: slice, encoding: .utf8)
                }
                return decodeEscapedString(start: start, end: start &+ len)
            }
            // RFC 8259 §7: unescaped control characters (U+0000..U+001F) are invalid in JSON strings.
            if c < 0x20 {
                return nil
            }
            if c >= 0x80 {
                hasNonASCII = true
            }
            if c == 0x5C {
                hasEscape = true
                guard pos &+ 1 < count else { return nil }
                pos &+= 2
                continue
            }
            pos &+= 1
        }
        return nil
    }

    @inline(never)
    private func decodeEscapedString(start: Int, end: Int) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        var i = start
        while i < end {
            let c = base[i]
            if c < 0x20 {
                return nil
            }
            if c == 0x5C {
                i &+= 1
                guard i < end else { return nil }
                switch base[i] {
                case 0x22: out.append(0x22)
                case 0x5C: out.append(0x5C)
                case 0x2F: out.append(0x2F)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                default: return nil
                }
                i &+= 1
            } else {
                out.append(c)
                i &+= 1
            }
        }
        return String(bytes: out, encoding: .utf8)
    }

    @inline(__always)
    private mutating func readOptionalString() -> (ok: Bool, value: String?) {
        skipWS()
        if consumeNull() { return (true, nil) }
        guard let s = readString() else { return (false, nil) }
        return (true, s)
    }

    @inline(__always)
    private mutating func consumeNull() -> Bool {
        if pos &+ 4 <= count &&
            base[pos] == 0x6E && base[pos &+ 1] == 0x75 && base[pos &+ 2] == 0x6C && base[pos &+ 3] == 0x6C {
            pos &+= 4
            return true
        }
        return false
    }

    @inline(__always)
    private mutating func readBool() -> Bool? {
        if pos < count && base[pos] != 0x74 && base[pos] != 0x66 {
            skipWS()
        }
        if pos &+ 4 <= count &&
            base[pos] == 0x74 && base[pos &+ 1] == 0x72 && base[pos &+ 2] == 0x75 && base[pos &+ 3] == 0x65 {
            pos &+= 4
            return true
        }
        if pos &+ 5 <= count &&
            base[pos] == 0x66 && base[pos &+ 1] == 0x61 && base[pos &+ 2] == 0x6C && base[pos &+ 3] == 0x73 && base[pos &+ 4] == 0x65 {
            pos &+= 5
            return false
        }
        return nil
    }

    @inline(__always)
    private mutating func readInt64() -> Int64? {
        if pos < count && base[pos] == 0x20 { skipWS() }
        guard pos < count else { return nil }
        var neg = false
        if base[pos] == 0x2D {
            neg = true
            pos &+= 1
            guard pos < count else { return nil }
        }
        let digitStart = pos
        var val: Int64 = 0
        while pos < count {
            let d = base[pos] &- 0x30
            if d <= 9 {
                val = val &* 10 &+ Int64(d)
                pos &+= 1
            } else {
                break
            }
        }
        let digits = pos &- digitStart
        guard digits > 0 && digits <= 18 else { return nil }
        return neg ? -val : val
    }

    @inline(__always)
    private mutating func readInt() -> Int? {
        readInt64().map(Int.init)
    }

    @inline(__always)
    private mutating func readOptionalInt() -> (ok: Bool, value: Int?) {
        skipWS()
        if consumeNull() { return (true, nil) }
        guard let v = readInt() else { return (false, nil) }
        return (true, v)
    }

    private static let posPow10: (
        Double, Double, Double, Double, Double, Double, Double, Double, Double,
        Double, Double, Double, Double, Double, Double, Double, Double, Double
    ) = (
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8,
        1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17
    )

    @inline(__always)
    private mutating func readDouble() -> Double? {
        if pos < count && base[pos] == 0x20 { skipWS() }
        let start = pos
        guard start < count else { return nil }

        var neg = false
        var i = start
        if base[i] == 0x2D {
            neg = true
            i &+= 1
            guard i < count else { return nil }
        }
        var mantissa: UInt64 = 0
        var totalSigDigits = 0
        var intDigits = 0
        while i < count {
            let d = base[i] &- 0x30
            if d <= 9 {
                if totalSigDigits < 18 {
                    mantissa = mantissa &* 10 &+ UInt64(d)
                    if mantissa != 0 { totalSigDigits &+= 1 }
                }
                intDigits &+= 1
                i &+= 1
            } else {
                break
            }
        }
        guard intDigits > 0 else { return nil }

        var fracDigits = 0
        var hasExp = false
        if i < count && base[i] == 0x2E {
            i &+= 1
            while i < count {
                let d = base[i] &- 0x30
                if d <= 9 {
                    if totalSigDigits < 18 {
                        mantissa = mantissa &* 10 &+ UInt64(d)
                        if mantissa != 0 { totalSigDigits &+= 1 }
                        fracDigits &+= 1
                    }
                    i &+= 1
                } else {
                    break
                }
            }
        }
        if i < count && (base[i] == 0x65 || base[i] == 0x45) {
            hasExp = true
            i &+= 1
            if i < count && (base[i] == 0x2B || base[i] == 0x2D) { i &+= 1 }
            while i < count && (base[i] &- 0x30) <= 9 { i &+= 1 }
        }

        // Exact IEEE-754 path when mantissa <= 2^53 (<= 15 significant digits) and exponent in table
        if !hasExp && totalSigDigits <= 15 && fracDigits <= 17 && mantissa <= 9_007_199_254_740_992 {
            pos = i
            var val = Double(mantissa)
            if fracDigits > 0 {
                let scale: Double = withUnsafePointer(to: Self.posPow10) { p in
                    p.withMemoryRebound(to: Double.self, capacity: 18) { $0[fracDigits] }
                }
                val /= scale
            }
            return neg ? -val : val
        }

        return parseDoubleFallback(start: start, end: i)
    }

    @inline(never)
    private mutating func parseDoubleFallback(start: Int, end: Int) -> Double? {
        let len = end - start
        guard len < 63 else { return nil }
        let parsed: Double? = withUnsafeTemporaryAllocation(of: CChar.self, capacity: 64) { tmp in
            memcpy(tmp.baseAddress!, base.advanced(by: start), len)
            tmp[len] = 0
            var endPtr: UnsafeMutablePointer<CChar>?
            let val = strtod(tmp.baseAddress!, &endPtr)
            guard let endPtr, endPtr == tmp.baseAddress!.advanced(by: len), val.isFinite else {
                return nil
            }
            return val
        }
        if parsed != nil { pos = end }
        return parsed
    }

    @inline(__always)
    private mutating func readISO8601Date() -> Date? {
        guard let (s, len) = readRawKeySlice() else { return nil }
        return Self.parseISO8601Bytes(base: base, start: s, end: s &+ len)
    }

    @inline(__always)
    static func parseISO8601Bytes(base: UnsafePointer<UInt8>, start: Int, end: Int) -> Date? {
        let len = end - start
        guard len >= 20 else { return nil }
        let p = base.advanced(by: start)
        guard p[4] == 0x2D, p[7] == 0x2D,
              (p[10] == 0x54 || p[10] == 0x74),
              p[13] == 0x3A, p[16] == 0x3A else { return nil }

        let y0 = Int(p[0]) &- 0x30; let y1 = Int(p[1]) &- 0x30
        let y2 = Int(p[2]) &- 0x30; let y3 = Int(p[3]) &- 0x30
        let m0 = Int(p[5]) &- 0x30; let m1 = Int(p[6]) &- 0x30
        let d0 = Int(p[8]) &- 0x30; let d1 = Int(p[9]) &- 0x30
        let h0 = Int(p[11]) &- 0x30; let h1 = Int(p[12]) &- 0x30
        let mi0 = Int(p[14]) &- 0x30; let mi1 = Int(p[15]) &- 0x30
        let s0 = Int(p[17]) &- 0x30; let s1 = Int(p[18]) &- 0x30

        guard (y0|y1|y2|y3|m0|m1|d0|d1|h0|h1|mi0|mi1|s0|s1) >= 0,
              y0 <= 9, y1 <= 9, y2 <= 9, y3 <= 9,
              m0 <= 9, m1 <= 9, d0 <= 9, d1 <= 9,
              h0 <= 9, h1 <= 9, mi0 <= 9, mi1 <= 9,
              s0 <= 9, s1 <= 9 else { return nil }

        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        let hour = h0 * 10 + h1
        let minute = mi0 * 10 + mi1
        let second = s0 * 10 + s1

        var idx = 19
        var fracSec: Double = 0.0
        if idx < len && p[idx] == 0x2E {
            idx &+= 1
            var scale = 0.1
            while idx < len {
                let d = Int(p[idx]) &- 0x30
                if d >= 0 && d <= 9 {
                    fracSec += Double(d) * scale
                    scale *= 0.1
                    idx &+= 1
                } else {
                    break
                }
            }
        }

        var tzOffsetSec = 0
        guard idx < len else { return nil }
        let tzChar = p[idx]
        if tzChar == 0x5A || tzChar == 0x7A {
            guard idx &+ 1 == len else { return nil }
        } else if tzChar == 0x2B || tzChar == 0x2D {
            let sign = (tzChar == 0x2B) ? 1 : -1
            let rem = len &- (idx &+ 1)
            if rem == 5 && p[idx &+ 3] == 0x3A {
                let th0 = Int(p[idx &+ 1]) &- 0x30; let th1 = Int(p[idx &+ 2]) &- 0x30
                let tm0 = Int(p[idx &+ 4]) &- 0x30; let tm1 = Int(p[idx &+ 5]) &- 0x30
                guard th0 >= 0 && th0 <= 9 && th1 >= 0 && th1 <= 9 &&
                      tm0 >= 0 && tm0 <= 9 && tm1 >= 0 && tm1 <= 9 else { return nil }
                tzOffsetSec = sign * ((th0 * 10 + th1) * 3600 + (tm0 * 10 + tm1) * 60)
            } else {
                return nil
            }
        } else {
            return nil
        }

        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * Int64(month > 2 ? month - 3 : month + 9) + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468

        let totalSec = Double(days * 86_400 + Int64(hour * 3600 + minute * 60 + second) - Int64(tzOffsetSec)) + fracSec
        return Date(timeIntervalSince1970: totalSec)
    }

    private mutating func skipValue(depth: Int = 0) -> Bool {
        guard depth < 16 else { return false }
        skipWS()
        guard pos < count else { return false }
        switch base[pos] {
        case 0x22:
            return readString() != nil
        case 0x7B:
            pos &+= 1
            if consume(0x7D) { return true }
            while true {
                guard readString() != nil, consume(0x3A), skipValue(depth: depth &+ 1) else { return false }
                if consume(0x2C) { continue }
                return consume(0x7D)
            }
        case 0x5B:
            pos &+= 1
            if consume(0x5D) { return true }
            while true {
                guard skipValue(depth: depth &+ 1) else { return false }
                if consume(0x2C) { continue }
                return consume(0x5D)
            }
        case 0x74, 0x66:
            return readBool() != nil
        case 0x6E:
            return consumeNull()
        default:
            return readDouble() != nil
        }
    }

    private mutating func readIntArray() -> [Int]? {
        guard consume(0x5B) else { return nil }
        var out: [Int] = []
        if consume(0x5D) { return out }
        out.reserveCapacity(4)
        while true {
            guard let v = readInt() else { return nil }
            out.append(v)
            if consume(0x2C) { continue }
            guard consume(0x5D) else { return nil }
            return out
        }
    }

    private mutating func readThermistorDict() -> [String: Double]? {
        guard consume(0x7B) else { return nil }
        var out: [String: Double] = [:]
        if consume(0x7D) { return out }
        out.reserveCapacity(3)
        while true {
            guard let k = readString(), consume(0x3A), let v = readDouble() else { return nil }
            out[k] = v
            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            return out
        }
    }

    private mutating func readStringDict() -> [String: String]? {
        guard consume(0x7B) else { return nil }
        var out: [String: String] = [:]
        if consume(0x7D) { return out }
        while true {
            guard let k = readString(), consume(0x3A), let v = readString() else { return nil }
            out[k] = v
            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            return out
        }
    }

    // MARK: - Domain Parsers

    mutating func parseCommand() -> IPCCommand? {
        guard consume(0x7B), let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
        let cmd: IPCCommand?
        if sliceEquals(ks, kl, "getStatus") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .getStatus
        } else if sliceEquals(ks, kl, "getMenuBarStatus") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .getMenuBarStatus
        } else if sliceEquals(ks, kl, "getMenuBarPowerStatus") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .getMenuBarPowerStatus
        } else if sliceEquals(ks, kl, "stopDischarge") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .stopDischarge
        } else if sliceEquals(ks, kl, "stopCalibration") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .stopCalibration
        } else if sliceEquals(ks, kl, "resetToDefaults") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .resetToDefaults
        } else if sliceEquals(ks, kl, "probeHardware") {
            guard consume(0x7B), consume(0x7D) else { return nil }
            cmd = .probeHardware
        } else if sliceEquals(ks, kl, "setChargeLimit") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let v = readInt(), consume(0x7D) else { return nil }
            cmd = .setChargeLimit(v)
        } else if sliceEquals(ks, kl, "setTopUp") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let b = readBool(), consume(0x7D) else { return nil }
            cmd = .setTopUp(b)
        } else if sliceEquals(ks, kl, "setPauseCharging") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let b = readBool(), consume(0x7D) else { return nil }
            cmd = .setPauseCharging(b)
        } else if sliceEquals(ks, kl, "startDischarge") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let v = readInt(), consume(0x7D) else { return nil }
            cmd = .startDischarge(v)
        } else if sliceEquals(ks, kl, "startCalibration") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "holdSeconds"),
                  consume(0x3A), let v = readInt(), consume(0x7D) else { return nil }
            cmd = .startCalibration(holdSeconds: v)
        } else if sliceEquals(ks, kl, "updateConfig") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let cfg = parseConfig(), consume(0x7D) else { return nil }
            cmd = .updateConfig(cfg)
        } else if sliceEquals(ks, kl, "patchConfig") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let patch = parseConfigPatch(), consume(0x7D) else { return nil }
            cmd = .patchConfig(patch)
        } else if sliceEquals(ks, kl, "upsertSchedule") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "_0"),
                  consume(0x3A), let sched = parseSchedule(), consume(0x7D) else { return nil }
            cmd = .upsertSchedule(sched)
        } else if sliceEquals(ks, kl, "toggleSchedule") {
            guard consume(0x7B) else { return nil }
            var id: UUID?
            var enabled: Bool?
            if !consume(0x7D) {
                while true {
                    guard let (ak, al) = readRawKeySlice(), consume(0x3A) else { return nil }
                    if al == 2 && sliceEquals(ak, al, "id") {
                        guard let (vs, vl) = readRawKeySlice(), let u = Self.parseUUIDBytes(base, vs, vl) else { return nil }
                        id = u
                    } else if al == 7 && sliceEquals(ak, al, "enabled") {
                        guard let b = readBool() else { return nil }
                        enabled = b
                    } else {
                        guard skipValue() else { return nil }
                    }
                    if consume(0x2C) { continue }
                    guard consume(0x7D) else { return nil }
                    break
                }
            }
            guard let id, let enabled else { return nil }
            cmd = .toggleSchedule(id: id, enabled: enabled)
        } else if sliceEquals(ks, kl, "deleteSchedule") {
            guard consume(0x7B), let (as0, al0) = readRawKeySlice(), sliceEquals(as0, al0, "id"),
                  consume(0x3A), let (vs, vl) = readRawKeySlice(), let id = Self.parseUUIDBytes(base, vs, vl),
                  consume(0x7D) else { return nil }
            cmd = .deleteSchedule(id: id)
        } else {
            return nil
        }
        guard consume(0x7D) else { return nil }
        skipWS()
        guard pos == count else { return nil }
        return cmd
    }

    mutating func parseResponse() -> IPCResponse? {
        guard consume(0x7B) else { return nil }
        var ok: Bool?
        var error: String?
        var status: DaemonStatus?
        var message: String?

        if !consume(0x7D) {
            while true {
                guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
                switch kl {
                case 2 where sliceEquals(ks, kl, "ok"):
                    guard let b = readBool() else { return nil }
                    ok = b
                case 5 where sliceEquals(ks, kl, "error"):
                    let r = readOptionalString()
                    guard r.ok else { return nil }
                    error = r.value
                case 6 where sliceEquals(ks, kl, "status"):
                    skipWS()
                    if consumeNull() {
                        status = nil
                    } else {
                        guard let st = parseDaemonStatus() else { return nil }
                        status = st
                    }
                case 7 where sliceEquals(ks, kl, "message"):
                    let r = readOptionalString()
                    guard r.ok else { return nil }
                    message = r.value
                default:
                    guard skipValue() else { return nil }
                }

                if consume(0x2C) { continue }
                guard consume(0x7D) else { return nil }
                break
            }
        }
        guard let okVal = ok else { return nil }
        skipWS()
        guard pos == count else { return nil }
        return IPCResponse(ok: okVal, error: error, status: status, message: message)
    }

    mutating func parseStatusStandalone() -> DaemonStatus? {
        guard let st = parseDaemonStatus() else { return nil }
        skipWS()
        guard pos == count else { return nil }
        return st
    }

    mutating func parseDaemonStatus() -> DaemonStatus? {
        guard consume(0x7B) else { return nil }
        var daemonVersion = VoltGuardPaths.version
        var daemonPid: Int32 = 0
        var uptimeSeconds = 0
        var configRevision: UInt64 = 0
        var telemetry: BatteryTelemetry?
        var config: VoltGuardConfig?
        var mode: OperatingMode = .holdingOnAC
        var targetBclm = 77
        var lastAppliedBclm: Int? = nil
        var lastHardwareError: String? = nil
        var lastPersistenceError: String? = nil
        var lastHardwareVerifiedAt: Date? = nil
        var sailingHolding = false
        var heatPaused = false
        var ch0jCapability: CH0JCapability = .unknown
        var ch0jActive = false
        var statusNote = ""
        var lastCalibrationOutcome: CalibrationOutcome = .none
        var lastCalibrationEndedAt: Date? = nil
        var lastFiredScheduleOccurrences: [String: String] = [:]
        var estimatedCyclesSaved: Double = 0
        var protectedHoursOnAC: Double = 0
        var savingsTrackingSince: Date? = nil
        var chargeControlBackend: ChargeControlBackend = .intelBCLM
        var adapterCutoffKey: AdapterCutoffKey? = nil
        var chargingInhibited = false
        var supportedNativeLimits: [Int] = []

        if !consume(0x7D) {
            while true {
                guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
                switch kl {
                case 4 where sliceEquals(ks, kl, "mode"):
                    guard let (vs, vl) = readRawKeySlice(), let m = Self.matchOperatingMode(base, vs, vl) else { return nil }
                    mode = m
                case 6 where sliceEquals(ks, kl, "config"):
                    guard let cfg = parseConfig() else { return nil }
                    config = cfg
                case 9 where sliceEquals(ks, kl, "daemonPid"):
                    guard let v = readInt(), let pid = Int32(exactly: v) else { return nil }
                    daemonPid = pid
                case 9 where sliceEquals(ks, kl, "telemetry"):
                    guard let t = parseTelemetry() else { return nil }
                    telemetry = t
                case 10 where sliceEquals(ks, kl, "targetBclm"):
                    guard let v = readInt() else { return nil }
                    targetBclm = v
                case 10 where sliceEquals(ks, kl, "heatPaused"):
                    guard let b = readBool() else { return nil }
                    heatPaused = b
                case 10 where sliceEquals(ks, kl, "ch0jActive"):
                    guard let b = readBool() else { return nil }
                    ch0jActive = b
                case 10 where sliceEquals(ks, kl, "statusNote"):
                    guard let s = readString() else { return nil }
                    statusNote = s
                case 13 where sliceEquals(ks, kl, "daemonVersion"):
                    guard let s = readString() else { return nil }
                    daemonVersion = s
                case 13 where sliceEquals(ks, kl, "uptimeSeconds"):
                    guard let v = readInt() else { return nil }
                    uptimeSeconds = v
                case 14 where sliceEquals(ks, kl, "configRevision"):
                    guard let v = readInt64(), v >= 0 else { return nil }
                    configRevision = UInt64(v)
                case 14 where sliceEquals(ks, kl, "sailingHolding"):
                    guard let b = readBool() else { return nil }
                    sailingHolding = b
                case 14 where sliceEquals(ks, kl, "ch0jCapability"):
                    guard let (vs, vl) = readRawKeySlice(), let c = Self.matchCH0JCapability(base, vs, vl) else { return nil }
                    ch0jCapability = c
                case 15 where sliceEquals(ks, kl, "lastAppliedBclm"):
                    let r = readOptionalInt(); guard r.ok else { return nil }
                    lastAppliedBclm = r.value
                case 17 where sliceEquals(ks, kl, "lastHardwareError"):
                    let r = readOptionalString(); guard r.ok else { return nil }
                    lastHardwareError = r.value
                case 20 where sliceEquals(ks, kl, "lastPersistenceError"):
                    let r = readOptionalString(); guard r.ok else { return nil }
                    lastPersistenceError = r.value
                case 18 where sliceEquals(ks, kl, "protectedHoursOnAC"):
                    guard let v = readDouble() else { return nil }
                    protectedHoursOnAC = v
                case 20 where sliceEquals(ks, kl, "estimatedCyclesSaved"):
                    guard let v = readDouble() else { return nil }
                    estimatedCyclesSaved = v
                case 20 where sliceEquals(ks, kl, "savingsTrackingSince"):
                    skipWS()
                    if consumeNull() {
                        savingsTrackingSince = nil
                    } else {
                        guard let d = readISO8601Date() else { return nil }
                        savingsTrackingSince = d
                    }
                case 22 where sliceEquals(ks, kl, "lastHardwareVerifiedAt"):
                    skipWS()
                    if consumeNull() {
                        lastHardwareVerifiedAt = nil
                    } else {
                        guard let d = readISO8601Date() else { return nil }
                        lastHardwareVerifiedAt = d
                    }
                case 22 where sliceEquals(ks, kl, "lastCalibrationOutcome"):
                    guard let (vs, vl) = readRawKeySlice(), let o = Self.matchCalibrationOutcome(base, vs, vl) else { return nil }
                    lastCalibrationOutcome = o
                case 22 where sliceEquals(ks, kl, "lastCalibrationEndedAt"):
                    skipWS()
                    if consumeNull() {
                        lastCalibrationEndedAt = nil
                    } else {
                        guard let d = readISO8601Date() else { return nil }
                        lastCalibrationEndedAt = d
                    }
                case 16 where sliceEquals(ks, kl, "adapterCutoffKey"):
                    skipWS()
                    if consumeNull() {
                        adapterCutoffKey = nil
                    } else {
                        guard let (vs, vl) = readRawKeySlice(), let k = Self.matchAdapterCutoffKey(base, vs, vl) else { return nil }
                        adapterCutoffKey = k
                    }
                case 17 where sliceEquals(ks, kl, "chargingInhibited"):
                    guard let b = readBool() else { return nil }
                    chargingInhibited = b
                case 20 where sliceEquals(ks, kl, "chargeControlBackend"):
                    guard let (vs, vl) = readRawKeySlice(), let be = Self.matchChargeControlBackend(base, vs, vl) else { return nil }
                    chargeControlBackend = be
                case 21 where sliceEquals(ks, kl, "supportedNativeLimits"):
                    guard let arr = readIntArray() else { return nil }
                    supportedNativeLimits = arr
                case 28 where sliceEquals(ks, kl, "lastFiredScheduleOccurrences"):
                    guard let dict = readStringDict() else { return nil }
                    lastFiredScheduleOccurrences = dict
                default:
                    guard skipValue() else { return nil }
                }

                if consume(0x2C) { continue }
                guard consume(0x7D) else { return nil }
                break
            }
        }

        return DaemonStatus(
            daemonVersion: daemonVersion,
            daemonPid: daemonPid,
            uptimeSeconds: uptimeSeconds,
            configRevision: configRevision,
            telemetry: telemetry ?? BatteryTelemetry(timestamp: Self.epochZero),
            config: config ?? VoltGuardConfig(),
            mode: mode,
            targetBclm: targetBclm,
            lastAppliedBclm: lastAppliedBclm,
            lastHardwareError: lastHardwareError,
            lastPersistenceError: lastPersistenceError,
            lastHardwareVerifiedAt: lastHardwareVerifiedAt,
            sailingHolding: sailingHolding,
            heatPaused: heatPaused,
            ch0jCapability: ch0jCapability,
            ch0jActive: ch0jActive,
            statusNote: statusNote,
            lastCalibrationOutcome: lastCalibrationOutcome,
            lastCalibrationEndedAt: lastCalibrationEndedAt,
            lastFiredScheduleOccurrences: lastFiredScheduleOccurrences,
            estimatedCyclesSaved: estimatedCyclesSaved,
            protectedHoursOnAC: protectedHoursOnAC,
            savingsTrackingSince: savingsTrackingSince,
            chargeControlBackend: chargeControlBackend,
            adapterCutoffKey: adapterCutoffKey,
            chargingInhibited: chargingInhibited,
            supportedNativeLimits: supportedNativeLimits
        )
    }

    @inline(__always)
    private static func matchChargeControlBackend(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> ChargeControlBackend? {
        let p = base.advanced(by: s)
        switch l {
        case 9 where bytesEqual(p, 9, "intelBCLM"): return .intelBCLM
        case 11 where bytesEqual(p, 11, "unsupported"): return .unsupported
        case 16 where bytesEqual(p, 16, "appleSiliconCHTE"): return .appleSiliconCHTE
        case 16 where bytesEqual(p, 16, "appleSiliconCH0B"): return .appleSiliconCH0B
        case 19 where bytesEqual(p, 19, "appleSiliconPowerUI"): return .appleSiliconPowerUI
        case 20 where bytesEqual(p, 20, "appleSiliconFirmware"): return .appleSiliconFirmware
        default: return nil
        }
    }

    @inline(__always)
    private static func matchAdapterCutoffKey(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> AdapterCutoffKey? {
        let p = base.advanced(by: s)
        guard l == 4 else { return nil }
        if bytesEqual(p, 4, "CH0J") { return .ch0j }
        if bytesEqual(p, 4, "CH0I") { return .ch0i }
        if bytesEqual(p, 4, "CHIE") { return .chie }
        return nil
    }

    @inline(__always)
    private static func matchCalibrationOutcome(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> CalibrationOutcome? {
        let p = base.advanced(by: s)
        switch l {
        case 4 where bytesEqual(p, 4, "none"): return CalibrationOutcome.none
        case 9 where bytesEqual(p, 9, "completed"): return .completed
        case 9 where bytesEqual(p, 9, "cancelled"): return .cancelled
        case 16 where bytesEqual(p, 16, "emergencyAborted"): return .emergencyAborted
        default: return nil
        }
    }

    @inline(__always)
    private static func matchOperatingMode(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> OperatingMode? {
        let p = base.advanced(by: s)
        switch l {
        case 5 where bytesEqual(p, 5, "topUp"): return .topUp
        case 7 where bytesEqual(p, 7, "sailing"): return .sailing
        case 8 where bytesEqual(p, 8, "disabled"): return .disabled
        case 8 where bytesEqual(p, 8, "charging"): return .charging
        case 9 where bytesEqual(p, 9, "onBattery"): return .onBattery
        case 10 where bytesEqual(p, 10, "pausedOnAC"): return .pausedOnAC
        case 11 where bytesEqual(p, 11, "holdingOnAC"): return .holdingOnAC
        case 11 where bytesEqual(p, 11, "discharging"): return .discharging
        case 11 where bytesEqual(p, 11, "calibrating"): return .calibrating
        case 13 where bytesEqual(p, 13, "heatProtected"): return .heatProtected
        case 23 where bytesEqual(p, 23, "dischargingManualNeeded"): return .dischargingManualNeeded
        default: return nil
        }
    }

    @inline(__always)
    private static func matchCH0JCapability(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> CH0JCapability? {
        let p = base.advanced(by: s)
        switch l {
        case 7 where bytesEqual(p, 7, "unknown"): return .unknown
        case 9 where bytesEqual(p, 9, "supported"): return .supported
        case 10 where bytesEqual(p, 10, "notPresent"): return .notPresent
        case 14 where bytesEqual(p, 14, "restrictedByOS"): return .restrictedByOS
        default: return nil
        }
    }

    @inline(__always)
    private static func matchCalibrationPhase(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> CalibrationPhase? {
        let p = base.advanced(by: s)
        switch l {
        case 4 where bytesEqual(p, 4, "idle"): return .idle
        case 11 where bytesEqual(p, 11, "holdingAt15"): return .holdingAt15
        case 13 where bytesEqual(p, 13, "chargingTo100"): return .chargingTo100
        case 15 where bytesEqual(p, 15, "dischargingTo15"): return .dischargingTo15
        case 15 where bytesEqual(p, 15, "rechargingTo100"): return .rechargingTo100
        case 17 where bytesEqual(p, 17, "holdingAt100First"): return .holdingAt100First
        case 17 where bytesEqual(p, 17, "holdingAt100Final"): return .holdingAt100Final
        default: return nil
        }
    }

    @inline(__always)
    private static func matchScheduleAction(_ base: UnsafePointer<UInt8>, _ s: Int, _ l: Int) -> ScheduleAction? {
        let p = base.advanced(by: s)
        switch l {
        case 5 where bytesEqual(p, 5, "topUp"): return .topUp
        case 8 where bytesEqual(p, 8, "setLimit"): return .setLimit
        case 13 where bytesEqual(p, 13, "enableSailing"): return .enableSailing
        case 14 where bytesEqual(p, 14, "disableSailing"): return .disableSailing
        case 16 where bytesEqual(p, 16, "startCalibration"): return .startCalibration
        default: return nil
        }
    }

    mutating func parseTelemetry() -> BatteryTelemetry? {
        guard consume(0x7B) else { return nil }
        var t = BatteryTelemetry(timestamp: Self.epochZero)
        var sawHasTempReading = false
        var sawTempIsFresh = false
        if consume(0x7D) { return t }

        while true {
            guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
            switch kl {
            case 5 where sliceEquals(ks, kl, "uiSoc"):
                guard let v = readInt() else { return nil }; t.uiSoc = v
            case 6 where sliceEquals(ks, kl, "rawSoc"):
                guard let v = readInt() else { return nil }; t.rawSoc = v
            case 7 where sliceEquals(ks, kl, "smcBclm"):
                let r = readOptionalInt(); guard r.ok else { return nil }; t.smcBclm = r.value
            case 7 where sliceEquals(ks, kl, "smcCh0j"):
                let r = readOptionalInt(); guard r.ok else { return nil }; t.smcCh0j = r.value
            case 9 where sliceEquals(ks, kl, "timestamp"):
                guard let d = readISO8601Date() else { return nil }; t.timestamp = d
            case 9 where sliceEquals(ks, kl, "voltageMv"):
                guard let v = readInt() else { return nil }; t.voltageMv = v
            case 10 where sliceEquals(ks, kl, "cycleCount"):
                guard let v = readInt() else { return nil }; t.cycleCount = v
            case 10 where sliceEquals(ks, kl, "amperageMa"):
                guard let v = readInt() else { return nil }; t.amperageMa = v
            case 10 where sliceEquals(ks, kl, "isCharging"):
                guard let b = readBool() else { return nil }; t.isCharging = b
            case 11 where sliceEquals(ks, kl, "adapterName"):
                guard let s = readString() else { return nil }; t.adapterName = s
            case 11 where sliceEquals(ks, kl, "cellDeltaMv"):
                guard let v = readInt() else { return nil }; t.cellDeltaMv = v
            case 12 where sliceEquals(ks, kl, "temperatureC"):
                guard let v = readDouble() else { return nil }; t.temperatureC = v
            case 12 where sliceEquals(ks, kl, "smcBclmFresh"):
                guard let b = readBool() else { return nil }; t.smcBclmFresh = b
            case 12 where sliceEquals(ks, kl, "smcCh0jFresh"):
                guard let b = readBool() else { return nil }; t.smcCh0jFresh = b
            case 12 where sliceEquals(ks, kl, "fullyCharged"):
                guard let b = readBool() else { return nil }; t.fullyCharged = b
            case 18 where sliceEquals(ks, kl, "temperatureIsFresh"):
                guard let b = readBool() else { return nil }; t.temperatureIsFresh = b; sawTempIsFresh = true
            case 21 where sliceEquals(ks, kl, "hasTemperatureReading"):
                guard let b = readBool() else { return nil }; t.hasTemperatureReading = b; sawHasTempReading = true
            case 13 where sliceEquals(ks, kl, "isSampleValid"):
                guard let b = readBool() else { return nil }; t.isSampleValid = b
            case 13 where sliceEquals(ks, kl, "hasSocReading"):
                guard let b = readBool() else { return nil }; t.hasSocReading = b
            case 13 where sliceEquals(ks, kl, "healthPercent"):
                guard let v = readDouble() else { return nil }; t.healthPercent = v
            case 14 where sliceEquals(ks, kl, "maxCapacityMah"):
                guard let v = readInt() else { return nil }; t.maxCapacityMah = v
            case 14 where sliceEquals(ks, kl, "cellVoltagesMv"):
                guard let arr = readIntArray() else { return nil }; t.cellVoltagesMv = arr
            case 15 where sliceEquals(ks, kl, "cellSourceIsSMC"):
                guard let b = readBool() else { return nil }; t.cellSourceIsSMC = b
            case 16 where sliceEquals(ks, kl, "designCycleCount"):
                guard let v = readInt() else { return nil }; t.designCycleCount = v
            case 24 where sliceEquals(ks, kl, "designCycleCountReported"):
                guard let b = readBool() else { return nil }; t.designCycleCountReported = b
            case 16 where sliceEquals(ks, kl, "systemPowerWatts"):
                guard let v = readDouble() else { return nil }; t.systemPowerWatts = v
            case 16 where sliceEquals(ks, kl, "adapterVoltageMv"):
                guard let v = readInt() else { return nil }; t.adapterVoltageMv = v
            case 16 where sliceEquals(ks, kl, "adapterCurrentMa"):
                guard let v = readInt() else { return nil }; t.adapterCurrentMa = v
            case 16 where sliceEquals(ks, kl, "thermistorTempsC"):
                guard let dict = readThermistorDict() else { return nil }; t.thermistorTempsC = dict
            case 16 where sliceEquals(ks, kl, "timeRemainingMin"):
                let r = readOptionalInt(); guard r.ok else { return nil }; t.timeRemainingMin = r.value
            case 17 where sliceEquals(ks, kl, "designCapacityMah"):
                guard let v = readInt() else { return nil }; t.designCapacityMah = v
            case 17 where sliceEquals(ks, kl, "batteryPowerWatts"):
                guard let v = readDouble() else { return nil }; t.batteryPowerWatts = v
            case 17 where sliceEquals(ks, kl, "adapterPowerWatts"):
                guard let v = readDouble() else { return nil }; t.adapterPowerWatts = v
            case 17 where sliceEquals(ks, kl, "adapterRatedWatts"):
                guard let v = readInt() else { return nil }; t.adapterRatedWatts = v
            case 17 where sliceEquals(ks, kl, "externalConnected"):
                guard let b = readBool() else { return nil }; t.externalConnected = b
            case 18 where sliceEquals(ks, kl, "currentCapacityMah"):
                guard let v = readInt() else { return nil }; t.currentCapacityMah = v
            case 20 where sliceEquals(ks, kl, "smcChargingInhibited"):
                skipWS()
                if consumeNull() { t.smcChargingInhibited = nil } else { guard let b = readBool() else { return nil }; t.smcChargingInhibited = b }
            case 16 where sliceEquals(ks, kl, "smcFirmwareUpper"):
                let r = readOptionalInt(); guard r.ok else { return nil }; t.smcFirmwareUpper = r.value
            case 16 where sliceEquals(ks, kl, "smcFirmwareLower"):
                let r = readOptionalInt(); guard r.ok else { return nil }; t.smcFirmwareLower = r.value
            default:
                guard skipValue() else { return nil }
            }

            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            if !sawHasTempReading {
                t.hasTemperatureReading = (t.temperatureC > 0 || !t.thermistorTempsC.isEmpty)
            }
            if !sawTempIsFresh {
                t.temperatureIsFresh = t.hasTemperatureReading
            }
            return t
        }
    }

    mutating func parseConfigPatch() -> ConfigPatch? {
        guard consume(0x7B) else { return nil }
        var p = ConfigPatch()
        if consume(0x7D) { return p }
        while true {
            guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
            switch kl {
            case 7 where sliceEquals(ks, kl, "enabled"):
                skipWS()
                if !consumeNull() { guard let b = readBool() else { return nil }; p.enabled = b }
            case 13 where sliceEquals(ks, kl, "chargeLimitUI"):
                let r = readOptionalInt(); guard r.ok else { return nil }; p.chargeLimitUI = r.value
            case 14 where sliceEquals(ks, kl, "hardwareOffset"):
                let r = readOptionalInt(); guard r.ok else { return nil }; p.hardwareOffset = r.value
            case 16 where sliceEquals(ks, kl, "expectedRevision"):
                skipWS()
                if !consumeNull() { guard let v = readInt64(), v >= 0 else { return nil }; p.expectedRevision = UInt64(v) }
            case 17 where sliceEquals(ks, kl, "sailingDifference"):
                let r = readOptionalInt(); guard r.ok else { return nil }; p.sailingDifference = r.value
            case 18 where sliceEquals(ks, kl, "sailingModeEnabled"):
                skipWS()
                if !consumeNull() { guard let b = readBool() else { return nil }; p.sailingModeEnabled = b }
            case 18 where sliceEquals(ks, kl, "enforceOnSleepWake"):
                skipWS()
                if !consumeNull() { guard let b = readBool() else { return nil }; p.enforceOnSleepWake = b }
            case 19 where sliceEquals(ks, kl, "sailingLowerBoundUI"):
                let r = readOptionalInt(); guard r.ok else { return nil }; p.sailingLowerBoundUI = r.value
            case 21 where sliceEquals(ks, kl, "heatProtectionEnabled"):
                skipWS()
                if !consumeNull() { guard let b = readBool() else { return nil }; p.heatProtectionEnabled = b }
            case 22 where sliceEquals(ks, kl, "topUpAutoRevertMinutes"):
                let r = readOptionalInt(); guard r.ok else { return nil }; p.topUpAutoRevertMinutes = r.value
            case 22 where sliceEquals(ks, kl, "heatProtectionMaxTempC"):
                skipWS()
                if !consumeNull() { guard let v = readDouble() else { return nil }; p.heatProtectionMaxTempC = v }
            case 25 where sliceEquals(ks, kl, "heatProtectionResumeTempC"):
                skipWS()
                if !consumeNull() { guard let v = readDouble() else { return nil }; p.heatProtectionResumeTempC = v }
            case 27 where sliceEquals(ks, kl, "preventSleepDuringActiveOps"):
                skipWS()
                if !consumeNull() { guard let b = readBool() else { return nil }; p.preventSleepDuringActiveOps = b }
            default:
                guard skipValue() else { return nil }
            }
            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            return p
        }
    }

    mutating func parseConfig() -> VoltGuardConfig? {
        guard consume(0x7B) else { return nil }
        var c = VoltGuardConfig()
        if consume(0x7D) { return c }

        while true {
            guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
            switch kl {
            case 7 where sliceEquals(ks, kl, "enabled"):
                guard let b = readBool() else { return nil }; c.enabled = b
            case 9 where sliceEquals(ks, kl, "schedules"):
                guard let arr = parseSchedules() else { return nil }; c.schedules = arr
            case 11 where sliceEquals(ks, kl, "topUpActive"):
                guard let b = readBool() else { return nil }; c.topUpActive = b
            case 11 where sliceEquals(ks, kl, "calibration"):
                guard let cal = parseCalibration() else { return nil }; c.calibration = cal
            case 13 where sliceEquals(ks, kl, "chargeLimitUI"):
                guard let v = readInt() else { return nil }; c.chargeLimitUI = v
            case 14 where sliceEquals(ks, kl, "hardwareOffset"):
                guard let v = readInt() else { return nil }; c.hardwareOffset = v
            case 17 where sliceEquals(ks, kl, "sailingDifference"):
                guard let v = readInt() else { return nil }; c.sailingDifference = v
            case 17 where sliceEquals(ks, kl, "dischargeTargetUI"):
                let r = readOptionalInt(); guard r.ok else { return nil }; c.dischargeTargetUI = r.value
            case 18 where sliceEquals(ks, kl, "sailingModeEnabled"):
                guard let b = readBool() else { return nil }; c.sailingModeEnabled = b
            case 18 where sliceEquals(ks, kl, "enforceOnSleepWake"):
                guard let b = readBool() else { return nil }; c.enforceOnSleepWake = b
            case 19 where sliceEquals(ks, kl, "pauseChargingActive"):
                guard let b = readBool() else { return nil }; c.pauseChargingActive = b
            case 19 where sliceEquals(ks, kl, "sailingLowerBoundUI"):
                let r = readOptionalInt(); guard r.ok else { return nil }; c.sailingLowerBoundUI = r.value
            case 21 where sliceEquals(ks, kl, "heatProtectionEnabled"):
                guard let b = readBool() else { return nil }; c.heatProtectionEnabled = b
            case 22 where sliceEquals(ks, kl, "topUpAutoRevertMinutes"):
                guard let v = readInt() else { return nil }; c.topUpAutoRevertMinutes = v
            case 22 where sliceEquals(ks, kl, "heatProtectionMaxTempC"):
                guard let v = readDouble() else { return nil }; c.heatProtectionMaxTempC = v
            case 25 where sliceEquals(ks, kl, "heatProtectionResumeTempC"):
                guard let v = readDouble() else { return nil }; c.heatProtectionResumeTempC = v
            case 27 where sliceEquals(ks, kl, "preventSleepDuringActiveOps"):
                guard let b = readBool() else { return nil }; c.preventSleepDuringActiveOps = b
            default:
                guard skipValue() else { return nil }
            }

            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            return c
        }
    }

    mutating func parseCalibration() -> CalibrationState? {
        guard consume(0x7B) else { return nil }
        var cal = CalibrationState()
        if consume(0x7D) { return cal }

        while true {
            guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
            switch kl {
            case 5 where sliceEquals(ks, kl, "phase"):
                guard let (vs, vl) = readRawKeySlice(), let p = Self.matchCalibrationPhase(base, vs, vl) else { return nil }
                cal.phase = p
            case 14 where sliceEquals(ks, kl, "phaseStartedAt"):
                skipWS()
                if consumeNull() {
                    cal.phaseStartedAt = nil
                } else {
                    guard let d = readISO8601Date() else { return nil }
                    cal.phaseStartedAt = d
                }
            case 19 where sliceEquals(ks, kl, "holdDurationSeconds"):
                guard let v = readInt() else { return nil }
                cal.holdDurationSeconds = v
            case 22 where sliceEquals(ks, kl, "holdAccumulatedSeconds"):
                guard let v = readDouble() else { return nil }
                cal.holdAccumulatedSeconds = v
            case 14 where sliceEquals(ks, kl, "lastHoldTickAt"):
                skipWS()
                if consumeNull() {
                    cal.lastHoldTickAt = nil
                } else {
                    guard let d = readISO8601Date() else { return nil }
                    cal.lastHoldTickAt = d
                }
            case 17 where sliceEquals(ks, kl, "needsManualUnplug"):
                guard let b = readBool() else { return nil }
                cal.needsManualUnplug = b
            case 17 where sliceEquals(ks, kl, "needsManualPlugIn"):
                guard let b = readBool() else { return nil }
                cal.needsManualPlugIn = b
            default:
                guard skipValue() else { return nil }
            }

            if consume(0x2C) { continue }
            guard consume(0x7D) else { return nil }
            return cal
        }
    }

    mutating func parseSchedules() -> [ChargeSchedule]? {
        guard consume(0x5B) else { return nil }
        var out: [ChargeSchedule] = []
        if consume(0x5D) { return out }
        while true {
            guard let s = parseSchedule() else { return nil }
            out.append(s)
            if consume(0x2C) { continue }
            guard consume(0x5D) else { return nil }
            return out
        }
    }

    mutating func parseSchedule() -> ChargeSchedule? {
        guard consume(0x7B) else { return nil }
        var id: UUID? = nil
        var name: String? = nil
        var enabled = true
        var weekdays: [Int]? = nil
        var hour: Int? = nil
        var minute: Int? = nil
        var action: ScheduleAction? = nil
        var limitValue: Int? = nil
        var holdDurationSeconds: Int? = nil

        if !consume(0x7D) {
            while true {
                guard let (ks, kl) = readRawKeySlice(), consume(0x3A) else { return nil }
                switch kl {
                case 2 where sliceEquals(ks, kl, "id"):
                    guard let (vs, vl) = readRawKeySlice(), let uuid = Self.parseUUIDBytes(base, vs, vl) else { return nil }
                    id = uuid
                case 4 where sliceEquals(ks, kl, "name"):
                    guard let s = readString() else { return nil }
                    name = s
                case 4 where sliceEquals(ks, kl, "hour"):
                    guard let v = readInt() else { return nil }
                    hour = v
                case 6 where sliceEquals(ks, kl, "minute"):
                    guard let v = readInt() else { return nil }
                    minute = v
                case 6 where sliceEquals(ks, kl, "action"):
                    guard let (vs, vl) = readRawKeySlice(), let act = Self.matchScheduleAction(base, vs, vl) else { return nil }
                    action = act
                case 7 where sliceEquals(ks, kl, "enabled"):
                    guard let b = readBool() else { return nil }
                    enabled = b
                case 8 where sliceEquals(ks, kl, "weekdays"):
                    guard let arr = readIntArray() else { return nil }
                    weekdays = arr
                case 10 where sliceEquals(ks, kl, "limitValue"):
                    let r = readOptionalInt(); guard r.ok else { return nil }
                    limitValue = r.value
                case 19 where sliceEquals(ks, kl, "holdDurationSeconds"):
                    let r = readOptionalInt(); guard r.ok else { return nil }
                    holdDurationSeconds = r.value
                default:
                    guard skipValue() else { return nil }
                }

                if consume(0x2C) { continue }
                guard consume(0x7D) else { return nil }
                break
            }
        }
        guard let id, let name, let weekdays, let hour, let minute, let action else {
            return nil
        }
        return ChargeSchedule(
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

    /// Parses standard 36-char RFC 4122 UUID directly from UTF-8 bytes without allocating a String.
    @inline(__always)
    private static func parseUUIDBytes(_ base: UnsafePointer<UInt8>, _ start: Int, _ len: Int) -> UUID? {
        guard len == 36 else { return nil }
        let p = base.advanced(by: start)
        guard p[8] == 0x2D && p[13] == 0x2D && p[18] == 0x2D && p[23] == 0x2D else { return nil }

        @inline(__always) func hexNib(_ b: UInt8) -> UInt8 {
            if b >= 0x30 && b <= 0x39 { return b &- 0x30 }
            if b >= 0x41 && b <= 0x46 { return b &- 0x37 }
            if b >= 0x61 && b <= 0x66 { return b &- 0x57 }
            return 0xFF
        }
        @inline(__always) func hexByte(_ idx: Int) -> UInt8? {
            let hi = hexNib(p[idx])
            let lo = hexNib(p[idx &+ 1])
            if (hi | lo) >= 16 { return nil }
            return (hi << 4) | lo
        }

        guard let b0 = hexByte(0), let b1 = hexByte(2), let b2 = hexByte(4), let b3 = hexByte(6),
              let b4 = hexByte(9), let b5 = hexByte(11),
              let b6 = hexByte(14), let b7 = hexByte(16),
              let b8 = hexByte(19), let b9 = hexByte(21),
              let b10 = hexByte(24), let b11 = hexByte(26),
              let b12 = hexByte(28), let b13 = hexByte(30),
              let b14 = hexByte(32), let b15 = hexByte(34) else {
            return nil
        }
        return UUID(uuid: (b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15))
    }
}
