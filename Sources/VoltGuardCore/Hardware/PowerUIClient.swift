import CPowerUIBridge
import Foundation

public struct PowerUIProbeResult: Sendable, Equatable {
    public var supported: Bool
    public var supportsEnableMCL: Bool
    public var availableLimits: [Int]
    public var currentLimit: Int?
    public var isEnabled: Bool?
    public var error: String?

    public init(
        supported: Bool = false,
        supportsEnableMCL: Bool = false,
        availableLimits: [Int] = [],
        currentLimit: Int? = nil,
        isEnabled: Bool? = nil,
        error: String? = nil
    ) {
        self.supported = supported
        self.supportsEnableMCL = supportsEnableMCL
        self.availableLimits = availableLimits
        self.currentLimit = currentLimit
        self.isEnabled = isEnabled
        self.error = error
    }
}

public enum PowerUIError: Error, LocalizedError, Sendable {
    case unavailable
    case callFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "PowerUI native charge limiting is unavailable on this Mac"
        case .callFailed(let message):
            return "PowerUI call failed: \(message)"
        }
    }
}

public protocol PowerUIControlling: AnyObject, Sendable {
    func probe() -> PowerUIProbeResult
    func getLimit() throws -> (limit: Int, enabled: Bool)
    func setLimit(_ limit: Int) throws
    func disable() throws
}

/// Thread-safe Swift wrapper around macOS 26.4+/27's private `PowerUI.framework`
/// (`PowerUISmartChargeClient`). Never restarts `powerd` or mutates private plists.
public final class PowerUIClient: PowerUIControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var cachedLimits: [Int] = []

    public init() {}

    public func probe() -> PowerUIProbeResult {
        lock.lock()
        defer { lock.unlock() }

        let supported = vg_powerui_is_supported() != 0
        let supportsEnable = vg_powerui_supports_enable_mcl() != 0
        guard supported else {
            return PowerUIProbeResult(
                supported: false,
                supportsEnableMCL: supportsEnable
            )
        }

        var errors: [String] = []
        var limits: [Int] = []
        do {
            limits = try fetchAvailableLimitsLocked()
            cachedLimits = limits
        } catch {
            errors.append(error.localizedDescription)
        }

        var currentLimit: Int? = nil
        var isEnabled: Bool? = nil
        do {
            let state = try getLimitLocked()
            currentLimit = state.limit
            isEnabled = state.enabled
        } catch {
            errors.append(error.localizedDescription)
        }

        return PowerUIProbeResult(
            supported: true,
            supportsEnableMCL: supportsEnable,
            availableLimits: limits,
            currentLimit: currentLimit,
            isEnabled: isEnabled,
            error: errors.isEmpty ? nil : errors.joined(separator: "; ")
        )
    }

    public func getLimit() throws -> (limit: Int, enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return try getLimitLocked()
    }

    public func setLimit(_ limit: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        if limit >= 100 {
            try disableLocked()
            return
        }
        if cachedLimits.isEmpty {
            cachedLimits = (try? fetchAvailableLimitsLocked()) ?? []
        }
        let target = Self.snapLimit(limit, to: cachedLimits)
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = vg_powerui_set_limit(Int32(target), &errPtr)
        if rc != 0 {
            throw Self.consumeError(errPtr, fallback: "setMCLLimit:\(target) failed")
        }
    }

    public func disable() throws {
        lock.lock()
        defer { lock.unlock() }
        try disableLocked()
    }

    public static func snapLimit(_ requested: Int, to available: [Int]) -> Int {
        let clamped = max(10, min(100, requested))
        guard !available.isEmpty else { return clamped }
        return available.min { a, b in
            let da = abs(a - clamped)
            let db = abs(b - clamped)
            if da != db { return da < db }
            return a < b
        } ?? clamped
    }

    /// Selects a native limit for inhibitory states (heat protection, pause, discharge,
    /// calibration low hold) without ever snapping *upward* to a higher discrete limit
    /// when a lower one exists.
    public static func inhibitoryLimit(_ requestedUpper: Int, available: [Int]) -> Int {
        let clamped = max(10, min(100, requestedUpper))
        guard !available.isEmpty else { return clamped }
        if let highestAtOrBelow = available.filter({ $0 <= clamped }).max() {
            return highestAtOrBelow
        }
        return available.min() ?? clamped
    }

    private func fetchAvailableLimitsLocked() throws -> [Int] {
        var buffer = [Int32](repeating: 0, count: 64)
        var outCount: Int32 = 0
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = buffer.withUnsafeMutableBufferPointer { ptr in
            vg_powerui_available_limits(ptr.baseAddress, Int32(ptr.count), &outCount, &errPtr)
        }
        guard rc == 0 else {
            throw Self.consumeError(errPtr, fallback: "availableChargeLimitsWithError: failed")
        }
        let count = max(0, min(buffer.count, Int(outCount)))
        return buffer[0..<count].map(Int.init).sorted()
    }

    private func getLimitLocked() throws -> (limit: Int, enabled: Bool) {
        var outLimit: Int32 = 0
        var outEnabled: Int32 = 0
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = vg_powerui_get_limit(&outLimit, &outEnabled, &errPtr)
        guard rc == 0 else {
            throw Self.consumeError(errPtr, fallback: "getMCLLimitWithError: failed")
        }
        return (limit: Int(outLimit), enabled: outEnabled != 0)
    }

    private func disableLocked() throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = vg_powerui_disable(&errPtr)
        guard rc == 0 else {
            throw Self.consumeError(errPtr, fallback: "disableMCL: failed")
        }
    }

    private static func consumeError(_ ptr: UnsafeMutablePointer<CChar>?, fallback: String) -> PowerUIError {
        guard let ptr else { return .callFailed(fallback) }
        defer { vg_powerui_free_error(ptr) }
        return .callFailed(String(cString: ptr))
    }
}
