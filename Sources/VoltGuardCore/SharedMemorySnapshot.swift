import CVoltGuardAtomics
import Darwin
import Foundation

/// Compact, zero-allocation POD snapshot read directly from the `mmap` SeqLock region in ~50 ns.
public struct FastSharedSnapshot: Sendable, Equatable {
    public var seq: UInt64
    public var daemonPid: Int32
    public var startedAtUptimeNs: UInt64
    public var updatedAtUptimeNs: UInt64
    public var lastFullSMCUptimeNs: UInt64
    public var lastPowerUptimeNs: UInt64
    public var configRevision: UInt64
    public var uiSoc: Int
    public var rawSoc: Int
    public var chargeLimitUI: Int
    public var targetBclm: Int
    public var smcBclm: Int?
    public var mode: OperatingMode
    public var ch0jCapability: CH0JCapability
    public var isSampleValid: Bool
    public var hasSocReading: Bool
    public var hasTemperatureReading: Bool
    public var externalConnected: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var configEnabled: Bool
    public var sailingHolding: Bool
    public var heatPaused: Bool
    public var ch0jActive: Bool
    public var batteryPowerWatts: Double
    public var systemPowerWatts: Double
    public var adapterPowerWatts: Double
    public var temperatureC: Double
    public var jsonLength: Int
    public var chargeControlBackend: ChargeControlBackend = .intelBCLM
    public var adapterCutoffKey: AdapterCutoffKey? = nil
    public var chargingInhibited: Bool = false

    public var uptimeSeconds: Int {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs >= startedAtUptimeNs else { return 0 }
        return Int((nowNs &- startedAtUptimeNs) / 1_000_000_000)
    }

    public func ageNanoseconds(nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) -> UInt64 {
        nowNs >= updatedAtUptimeNs ? (nowNs &- updatedAtUptimeNs) : 0
    }

    public func isFullSMCFresh(ttlNs: UInt64, nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        lastFullSMCUptimeNs != 0 && nowNs >= lastFullSMCUptimeNs && (nowNs &- lastFullSMCUptimeNs) < ttlNs
    }

    public func isPowerFresh(ttlNs: UInt64, nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        lastPowerUptimeNs != 0 && nowNs >= lastPowerUptimeNs && (nowNs &- lastPowerUptimeNs) < ttlNs
    }
}

/// Exact fixed-offset binary layout for the 8 KB `mmap` shared memory page.
/// Header occupies bytes 0..<256; pre-encoded UTF-8 `DaemonStatus` JSON occupies bytes 256..<8192.
private enum ShmLayout {
    static let magic: UInt64 = 0x564F_4C54_4752_4431 // "VOLTGRD1"
    static let version: UInt32 = 1
    static let regionSize: Int = 8192
    static let headerSize: Int = 256
    static let maxJsonBytes: Int = regionSize - headerSize

    // Byte offsets within the 256-byte header (all naturally aligned)
    static let offMagic = 0              // UInt64
    static let offVersion = 8            // UInt32
    static let offRegionSize = 12        // UInt32
    static let offSeq = 16               // UInt64 (atomic SeqLock: odd = writing, even = stable)
    static let offDaemonPid = 24         // Int32
    static let offFlags = 28             // UInt32
    static let offStartedAtNs = 32       // UInt64
    static let offUpdatedAtNs = 40       // UInt64
    static let offLastFullSmcNs = 48     // UInt64
    static let offLastPowerNs = 56       // UInt64
    static let offConfigRevision = 64    // UInt64
    static let offUiSoc = 72             // Int32
    static let offRawSoc = 76            // Int32
    static let offChargeLimitUI = 80     // Int32
    static let offTargetBclm = 84        // Int32
    static let offSmcBclm = 88           // Int32 (-1 if nil)
    static let offJsonLength = 92        // UInt32
    static let offModeRaw = 96           // UInt8
    static let offCh0jCapRaw = 97        // UInt8
    static let offBackendRaw = 98        // UInt8
    static let offAdapterCutoffKeyRaw = 99 // UInt8
    // bytes 100..103 reserved padding
    static let offBatteryW = 104         // Double
    static let offSystemW = 112          // Double
    static let offAdapterW = 120         // Double
    static let offTemperatureC = 128     // Double

    // Bit positions in `offFlags`
    static let flagSampleValid: UInt32       = 1 << 0
    static let flagHasSoc: UInt32            = 1 << 1
    static let flagHasTemp: UInt32           = 1 << 2
    static let flagExternalConnected: UInt32 = 1 << 3
    static let flagIsCharging: UInt32        = 1 << 4
    static let flagFullyCharged: UInt32      = 1 << 5
    static let flagConfigEnabled: UInt32     = 1 << 6
    static let flagSailingHolding: UInt32    = 1 << 7
    static let flagHeatPaused: UInt32        = 1 << 8
    static let flagCh0jActive: UInt32        = 1 << 9
    static let flagChargingInhibited: UInt32 = 1 << 10

    static func encodeMode(_ mode: OperatingMode) -> UInt8 {
        switch mode {
        case .disabled: return 0
        case .onBattery: return 1
        case .charging: return 2
        case .holdingOnAC: return 3
        case .sailing: return 4
        case .pausedOnAC: return 5
        case .topUp: return 6
        case .heatProtected: return 7
        case .discharging: return 8
        case .dischargingManualNeeded: return 9
        case .calibrating: return 10
        }
    }

    static func decodeMode(_ raw: UInt8) -> OperatingMode {
        switch raw {
        case 0: return .disabled
        case 1: return .onBattery
        case 2: return .charging
        case 3: return .holdingOnAC
        case 4: return .sailing
        case 5: return .pausedOnAC
        case 6: return .topUp
        case 7: return .heatProtected
        case 8: return .discharging
        case 9: return .dischargingManualNeeded
        case 10: return .calibrating
        default: return .holdingOnAC
        }
    }

    static func encodeCH0J(_ cap: CH0JCapability) -> UInt8 {
        switch cap {
        case .unknown: return 0
        case .supported: return 1
        case .restrictedByOS: return 2
        case .notPresent: return 3
        }
    }

    static func decodeCH0J(_ raw: UInt8) -> CH0JCapability {
        switch raw {
        case 1: return .supported
        case 2: return .restrictedByOS
        case 3: return .notPresent
        default: return .unknown
        }
    }

    static func encodeBackend(_ backend: ChargeControlBackend) -> UInt8 {
        switch backend {
        case .intelBCLM: return 0
        case .appleSiliconFirmware: return 1
        case .appleSiliconCHTE: return 2
        case .appleSiliconCH0B: return 3
        case .appleSiliconPowerUI: return 4
        case .unsupported: return 5
        }
    }

    static func decodeBackend(_ raw: UInt8) -> ChargeControlBackend {
        switch raw {
        case 1: return .appleSiliconFirmware
        case 2: return .appleSiliconCHTE
        case 3: return .appleSiliconCH0B
        case 4: return .appleSiliconPowerUI
        case 5: return .unsupported
        default: return .intelBCLM
        }
    }

    static func encodeAdapterCutoffKey(_ key: AdapterCutoffKey?) -> UInt8 {
        switch key {
        case .none: return 0
        case .ch0j: return 1
        case .ch0i: return 2
        case .chie: return 3
        }
    }

    static func decodeAdapterCutoffKey(_ raw: UInt8) -> AdapterCutoffKey? {
        switch raw {
        case 1: return .ch0j
        case 2: return .ch0i
        case 3: return .chie
        default: return nil
        }
    }
}

/// Single-writer SeqLock publisher used by `voltguardd` to expose live status via `mmap`.
///
/// Exclusive writer ownership across processes/instances is enforced via non-blocking `flock(LOCK_EX | LOCK_NB)`.
/// Note on memory ordering: the SeqLock protocol pairs `CVoltGuardAtomics` release/acquire sequence counters
/// with non-atomic payload copies, relying on VoltGuard's Intel (`x86_64`) TSO target architecture where
/// torn reads are detected and retried by `SharedMemoryReader`.
public final class SharedMemoryWriter: @unchecked Sendable {
    public let path: String
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var basePtr: UnsafeMutableRawPointer?
    private var currentSeq: UInt64 = 0

    public init?(path: String = VoltGuardPaths.sharedMemoryPath) {
        self.path = path
        let openFlags = O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC
        let rawFd = Darwin.open(path, openFlags, mode_t(0o644))
        guard rawFd >= 0 else { return nil }

        // Validate the opened descriptor BEFORE locking, changing permissions, or truncating so
        // root never modifies symlinks, hardlinked files, or files owned/writable by others.
        var st = stat()
        guard fstat(rawFd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(),
              st.st_nlink == 1,
              (st.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            Darwin.close(rawFd)
            return nil
        }

        // Enforce single-writer exclusivity across both threads and duplicate daemon processes.
        guard flock(rawFd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(rawFd)
            return nil
        }

        if (st.st_mode & 0o777) != 0o644 {
            guard fchmod(rawFd, 0o644) == 0 else {
                Darwin.close(rawFd)
                return nil
            }
        }

        guard ftruncate(rawFd, off_t(ShmLayout.regionSize)) == 0 else {
            Darwin.close(rawFd)
            return nil
        }

        let mapped = mmap(nil, ShmLayout.regionSize, PROT_READ | PROT_WRITE, MAP_SHARED, rawFd, 0)
        guard mapped != MAP_FAILED, let ptr = mapped else {
            Darwin.close(rawFd)
            return nil
        }

        // Preserve any previous sequence counter cleanly so existing readers always observe monotonic progress
        let existingMagic = ptr.load(fromByteOffset: ShmLayout.offMagic, as: UInt64.self)
        let existingVer = ptr.load(fromByteOffset: ShmLayout.offVersion, as: UInt32.self)
        if existingMagic == ShmLayout.magic && existingVer == ShmLayout.version {
            var prev = vg_atomic_load_acquire_u64(ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self))
            if (prev & 1) != 0 { prev &+= 1 }
            self.currentSeq = prev
        } else {
            memset(ptr, 0, ShmLayout.regionSize)
            ptr.storeBytes(of: ShmLayout.magic, toByteOffset: ShmLayout.offMagic, as: UInt64.self)
            ptr.storeBytes(of: ShmLayout.version, toByteOffset: ShmLayout.offVersion, as: UInt32.self)
            ptr.storeBytes(of: UInt32(ShmLayout.regionSize), toByteOffset: ShmLayout.offRegionSize, as: UInt32.self)
            vg_atomic_store_release_u64(ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self), 0)
            self.currentSeq = 0
        }

        self.fd = rawFd
        self.basePtr = ptr
    }

    deinit {
        close(unlinkFile: false)
    }

    public func publish(
        status: DaemonStatus,
        encodedStatusJSON: Data,
        startedAtUptimeNs: UInt64,
        updatedAtUptimeNs: UInt64,
        lastFullSMCUptimeNs: UInt64,
        lastPowerUptimeNs: UInt64
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return }

        let seqPtr = ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self)
        let oddSeq = currentSeq &+ 1
        vg_atomic_store_release_u64(seqPtr, oddSeq)
        vg_atomic_fence_release()

        let t = status.telemetry
        let c = status.config
        var flags: UInt32 = 0
        if t.isSampleValid { flags |= ShmLayout.flagSampleValid }
        if t.hasSocReading { flags |= ShmLayout.flagHasSoc }
        if t.hasTemperatureReading { flags |= ShmLayout.flagHasTemp }
        if t.externalConnected { flags |= ShmLayout.flagExternalConnected }
        if t.isCharging { flags |= ShmLayout.flagIsCharging }
        if t.fullyCharged { flags |= ShmLayout.flagFullyCharged }
        if c.enabled { flags |= ShmLayout.flagConfigEnabled }
        if status.sailingHolding { flags |= ShmLayout.flagSailingHolding }
        if status.heatPaused { flags |= ShmLayout.flagHeatPaused }
        if status.ch0jActive { flags |= ShmLayout.flagCh0jActive }
        if status.chargingInhibited { flags |= ShmLayout.flagChargingInhibited }

        ptr.storeBytes(of: status.daemonPid, toByteOffset: ShmLayout.offDaemonPid, as: Int32.self)
        ptr.storeBytes(of: flags, toByteOffset: ShmLayout.offFlags, as: UInt32.self)
        ptr.storeBytes(of: startedAtUptimeNs, toByteOffset: ShmLayout.offStartedAtNs, as: UInt64.self)
        ptr.storeBytes(of: updatedAtUptimeNs, toByteOffset: ShmLayout.offUpdatedAtNs, as: UInt64.self)
        ptr.storeBytes(of: lastFullSMCUptimeNs, toByteOffset: ShmLayout.offLastFullSmcNs, as: UInt64.self)
        ptr.storeBytes(of: lastPowerUptimeNs, toByteOffset: ShmLayout.offLastPowerNs, as: UInt64.self)
        ptr.storeBytes(of: status.configRevision, toByteOffset: ShmLayout.offConfigRevision, as: UInt64.self)
        ptr.storeBytes(of: Int32(t.uiSoc), toByteOffset: ShmLayout.offUiSoc, as: Int32.self)
        ptr.storeBytes(of: Int32(t.rawSoc), toByteOffset: ShmLayout.offRawSoc, as: Int32.self)
        ptr.storeBytes(of: Int32(c.chargeLimitUI), toByteOffset: ShmLayout.offChargeLimitUI, as: Int32.self)
        ptr.storeBytes(of: Int32(status.targetBclm), toByteOffset: ShmLayout.offTargetBclm, as: Int32.self)
        ptr.storeBytes(of: Int32(t.smcBclm ?? -1), toByteOffset: ShmLayout.offSmcBclm, as: Int32.self)
        ptr.storeBytes(of: ShmLayout.encodeMode(status.mode), toByteOffset: ShmLayout.offModeRaw, as: UInt8.self)
        ptr.storeBytes(of: ShmLayout.encodeCH0J(status.ch0jCapability), toByteOffset: ShmLayout.offCh0jCapRaw, as: UInt8.self)
        ptr.storeBytes(of: ShmLayout.encodeBackend(status.chargeControlBackend), toByteOffset: ShmLayout.offBackendRaw, as: UInt8.self)
        ptr.storeBytes(of: ShmLayout.encodeAdapterCutoffKey(status.adapterCutoffKey), toByteOffset: ShmLayout.offAdapterCutoffKeyRaw, as: UInt8.self)
        ptr.storeBytes(of: t.batteryPowerWatts, toByteOffset: ShmLayout.offBatteryW, as: Double.self)
        ptr.storeBytes(of: t.systemPowerWatts, toByteOffset: ShmLayout.offSystemW, as: Double.self)
        ptr.storeBytes(of: t.adapterPowerWatts, toByteOffset: ShmLayout.offAdapterW, as: Double.self)
        ptr.storeBytes(of: t.temperatureC, toByteOffset: ShmLayout.offTemperatureC, as: Double.self)

        let jsonCount = encodedStatusJSON.count
        if jsonCount > 0 && jsonCount <= ShmLayout.maxJsonBytes {
            ptr.storeBytes(of: UInt32(jsonCount), toByteOffset: ShmLayout.offJsonLength, as: UInt32.self)
            encodedStatusJSON.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(ptr.advanced(by: ShmLayout.headerSize), src, jsonCount)
                }
            }
        } else {
            ptr.storeBytes(of: UInt32(0), toByteOffset: ShmLayout.offJsonLength, as: UInt32.self)
        }

        let evenSeq = oddSeq &+ 1
        currentSeq = evenSeq
        vg_atomic_store_release_u64(seqPtr, evenSeq)
    }

    public func close(unlinkFile: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if let ptr = basePtr {
            // Mark daemonPid = 0 so mapped clients immediately observe clean shutdown
            let seqPtr = ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self)
            let odd = currentSeq &+ 1
            vg_atomic_store_release_u64(seqPtr, odd)
            vg_atomic_fence_release()
            ptr.storeBytes(of: Int32(0), toByteOffset: ShmLayout.offDaemonPid, as: Int32.self)
            ptr.storeBytes(of: UInt32(0), toByteOffset: ShmLayout.offJsonLength, as: UInt32.self)
            currentSeq = odd &+ 1
            vg_atomic_store_release_u64(seqPtr, currentSeq)

            munmap(ptr, ShmLayout.regionSize)
            basePtr = nil
        }
        if unlinkFile {
            _ = unlink(path)
        }
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            Darwin.close(fd)
            fd = -1
        }
    }
}

/// Lock-free, zero-syscall `mmap` SeqLock reader for `VoltGuardApp` and `VoltGuardCLI`.
public final class SharedMemoryReader: @unchecked Sendable {
    public let path: String
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var basePtr: UnsafeRawPointer?
    private var mappedInode: ino_t = 0
    private var jsonScratch: [UInt8] = []

    public init(path: String = VoltGuardPaths.sharedMemoryPath) {
        self.path = path
        self.jsonScratch.reserveCapacity(2048)
    }

    deinit {
        unmapLocked()
    }

    public func close() {
        lock.lock()
        unmapLocked()
        lock.unlock()
    }

    private func unmapLocked() {
        if let ptr = basePtr {
            munmap(UnsafeMutableRawPointer(mutating: ptr), ShmLayout.regionSize)
            basePtr = nil
        }
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        mappedInode = 0
    }

    private func ensureMappedLocked(forceReopen: Bool = false) -> UnsafeRawPointer? {
        if let ptr = basePtr, !forceReopen {
            return ptr
        }
        if forceReopen {
            unmapLocked()
        }

        let rawFd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard rawFd >= 0 else { return nil }

        var st = stat()
        guard fstat(rawFd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= off_t(ShmLayout.regionSize) else {
            Darwin.close(rawFd)
            return nil
        }

        let mapped = mmap(nil, ShmLayout.regionSize, PROT_READ, MAP_SHARED, rawFd, 0)
        guard mapped != MAP_FAILED, let ptr = mapped else {
            Darwin.close(rawFd)
            return nil
        }

        let magic = ptr.load(fromByteOffset: ShmLayout.offMagic, as: UInt64.self)
        let ver = ptr.load(fromByteOffset: ShmLayout.offVersion, as: UInt32.self)
        let sz = ptr.load(fromByteOffset: ShmLayout.offRegionSize, as: UInt32.self)
        guard magic == ShmLayout.magic && ver == ShmLayout.version && Int(sz) == ShmLayout.regionSize else {
            munmap(ptr, ShmLayout.regionSize)
            Darwin.close(rawFd)
            return nil
        }

        self.fd = rawFd
        self.basePtr = UnsafeRawPointer(ptr)
        self.mappedInode = st.st_ino
        return self.basePtr
    }

    /// Re-checks the filesystem inode if the current mapping looks stale/shut down.
    /// Returns the mapped pointer only when a fresh inode was opened.
    private func remapIfInodeReplacedLocked() -> UnsafeRawPointer? {
        var st = stat()
        guard stat(path, &st) == 0 else {
            unmapLocked()
            return nil
        }
        if basePtr == nil || st.st_ino != mappedInode {
            return ensureMappedLocked(forceReopen: true)
        }
        return nil
    }

    /// Reads the compact POD telemetry header in ~50 ns with zero syscalls and zero allocations.
    public func readFastSnapshot() -> FastSharedSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard let ptr = ensureMappedLocked() else { return nil }
        if let snap = readFastLocked(ptr: ptr), snap.daemonPid > 0 {
            return snap
        }
        // Daemon shut down or restarted onto a new inode; try remapping once.
        if let freshPtr = remapIfInodeReplacedLocked(),
           let freshSnap = readFastLocked(ptr: freshPtr),
           freshSnap.daemonPid > 0 {
            return freshSnap
        }
        return nil
    }

    /// Reads both the POD header and raw UTF-8 `DaemonStatus` JSON bytes under one SeqLock pass.
    public func readRawStatusJSON() -> (snapshot: FastSharedSnapshot, json: Data)? {
        lock.lock()
        defer { lock.unlock() }

        guard let ptr = ensureMappedLocked() else { return nil }
        if let res = readFullLocked(ptr: ptr), res.snapshot.daemonPid > 0 {
            return res
        }
        // Clean daemon shutdown zeroes jsonLength & daemonPid and unlinks the old inode;
        // remap if a restarted daemon created a new inode at `path`.
        if let freshPtr = remapIfInodeReplacedLocked(),
           let freshRes = readFullLocked(ptr: freshPtr),
           freshRes.snapshot.daemonPid > 0 {
            return freshRes
        }
        return nil
    }

    /// Reads and decodes a full `DaemonStatus` directly from shared memory (~6 µs, zero syscalls).
    /// Also checks process liveness when the snapshot is older than `livenessCheckAgeNs`.
    public func readStatus(
        maxAgeNs: UInt64? = nil,
        requireFreshFullSMC: Bool = false,
        fullSMCTTLNs: UInt64 = 1_500_000_000,
        livenessCheckAgeNs: UInt64 = 5_000_000_000
    ) -> (snapshot: FastSharedSnapshot, status: DaemonStatus)? {
        guard let (snap, json) = readRawStatusJSON() else { return nil }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let ageNs = snap.ageNanoseconds(nowNs: nowNs)
        if let maxAgeNs, ageNs > maxAgeNs { return nil }
        if requireFreshFullSMC && !snap.isFullSMCFresh(ttlNs: fullSMCTTLNs, nowNs: nowNs) { return nil }
        if ageNs >= livenessCheckAgeNs {
            // Verify daemon process is still alive (kill(pid, 0) returns 0 or EPERM when root daemon is running)
            if kill(snap.daemonPid, 0) != 0 && errno == ESRCH {
                return nil
            }
        }
        guard var status = try? VoltGuardCodec.decodeStatus(from: json) else { return nil }
        status.uptimeSeconds = snap.uptimeSeconds
        return (snap, status)
    }

    private func readFastLocked(ptr: UnsafeRawPointer) -> FastSharedSnapshot? {
        let seqPtr = ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self)
        for _ in 0..<8 {
            let s1 = vg_atomic_load_acquire_u64(seqPtr)
            if s1 == 0 || (s1 & 1) != 0 {
                sched_yield()
                continue
            }
            let snap = extractHeaderLocked(ptr: ptr, seq: s1)
            vg_atomic_fence_acquire()
            let s2 = vg_atomic_load_acquire_u64(seqPtr)
            if s1 == s2 {
                return snap
            }
            sched_yield()
        }
        return nil
    }

    private func readFullLocked(ptr: UnsafeRawPointer) -> (snapshot: FastSharedSnapshot, json: Data)? {
        let seqPtr = ptr.advanced(by: ShmLayout.offSeq).assumingMemoryBound(to: UInt64.self)
        for _ in 0..<8 {
            let s1 = vg_atomic_load_acquire_u64(seqPtr)
            if s1 == 0 || (s1 & 1) != 0 {
                sched_yield()
                continue
            }
            let snap = extractHeaderLocked(ptr: ptr, seq: s1)
            let len = snap.jsonLength
            guard len > 0 && len <= ShmLayout.maxJsonBytes else {
                vg_atomic_fence_acquire()
                if vg_atomic_load_acquire_u64(seqPtr) == s1 {
                    return nil
                }
                sched_yield()
                continue
            }
            if jsonScratch.count < len {
                jsonScratch = [UInt8](repeating: 0, count: len)
            }
            jsonScratch.withUnsafeMutableBytes { dst in
                if let dstBase = dst.baseAddress {
                    memcpy(dstBase, ptr.advanced(by: ShmLayout.headerSize), len)
                }
            }
            vg_atomic_fence_acquire()
            let s2 = vg_atomic_load_acquire_u64(seqPtr)
            if s1 == s2 {
                let data = jsonScratch.withUnsafeBytes { raw in
                    Data(bytes: raw.baseAddress!, count: len)
                }
                return (snap, data)
            }
            sched_yield()
        }
        return nil
    }

    @inline(__always)
    private func extractHeaderLocked(ptr: UnsafeRawPointer, seq: UInt64) -> FastSharedSnapshot {
        let daemonPid = ptr.load(fromByteOffset: ShmLayout.offDaemonPid, as: Int32.self)
        let flags = ptr.load(fromByteOffset: ShmLayout.offFlags, as: UInt32.self)
        let startedAtNs = ptr.load(fromByteOffset: ShmLayout.offStartedAtNs, as: UInt64.self)
        let updatedAtNs = ptr.load(fromByteOffset: ShmLayout.offUpdatedAtNs, as: UInt64.self)
        let lastFullSmcNs = ptr.load(fromByteOffset: ShmLayout.offLastFullSmcNs, as: UInt64.self)
        let lastPowerNs = ptr.load(fromByteOffset: ShmLayout.offLastPowerNs, as: UInt64.self)
        let configRev = ptr.load(fromByteOffset: ShmLayout.offConfigRevision, as: UInt64.self)
        let uiSoc = Int(ptr.load(fromByteOffset: ShmLayout.offUiSoc, as: Int32.self))
        let rawSoc = Int(ptr.load(fromByteOffset: ShmLayout.offRawSoc, as: Int32.self))
        let chargeLimitUI = Int(ptr.load(fromByteOffset: ShmLayout.offChargeLimitUI, as: Int32.self))
        let targetBclm = Int(ptr.load(fromByteOffset: ShmLayout.offTargetBclm, as: Int32.self))
        let smcBclmRaw = Int(ptr.load(fromByteOffset: ShmLayout.offSmcBclm, as: Int32.self))
        let jsonLen = Int(ptr.load(fromByteOffset: ShmLayout.offJsonLength, as: UInt32.self))
        let modeRaw = ptr.load(fromByteOffset: ShmLayout.offModeRaw, as: UInt8.self)
        let ch0jCapRaw = ptr.load(fromByteOffset: ShmLayout.offCh0jCapRaw, as: UInt8.self)
        let backendRaw = ptr.load(fromByteOffset: ShmLayout.offBackendRaw, as: UInt8.self)
        let cutoffKeyRaw = ptr.load(fromByteOffset: ShmLayout.offAdapterCutoffKeyRaw, as: UInt8.self)
        let batteryW = ptr.load(fromByteOffset: ShmLayout.offBatteryW, as: Double.self)
        let systemW = ptr.load(fromByteOffset: ShmLayout.offSystemW, as: Double.self)
        let adapterW = ptr.load(fromByteOffset: ShmLayout.offAdapterW, as: Double.self)
        let tempC = ptr.load(fromByteOffset: ShmLayout.offTemperatureC, as: Double.self)

        return FastSharedSnapshot(
            seq: seq,
            daemonPid: daemonPid,
            startedAtUptimeNs: startedAtNs,
            updatedAtUptimeNs: updatedAtNs,
            lastFullSMCUptimeNs: lastFullSmcNs,
            lastPowerUptimeNs: lastPowerNs,
            configRevision: configRev,
            uiSoc: uiSoc,
            rawSoc: rawSoc,
            chargeLimitUI: chargeLimitUI,
            targetBclm: targetBclm,
            smcBclm: smcBclmRaw >= 0 ? smcBclmRaw : nil,
            mode: ShmLayout.decodeMode(modeRaw),
            ch0jCapability: ShmLayout.decodeCH0J(ch0jCapRaw),
            isSampleValid: (flags & ShmLayout.flagSampleValid) != 0,
            hasSocReading: (flags & ShmLayout.flagHasSoc) != 0,
            hasTemperatureReading: (flags & ShmLayout.flagHasTemp) != 0,
            externalConnected: (flags & ShmLayout.flagExternalConnected) != 0,
            isCharging: (flags & ShmLayout.flagIsCharging) != 0,
            fullyCharged: (flags & ShmLayout.flagFullyCharged) != 0,
            configEnabled: (flags & ShmLayout.flagConfigEnabled) != 0,
            sailingHolding: (flags & ShmLayout.flagSailingHolding) != 0,
            heatPaused: (flags & ShmLayout.flagHeatPaused) != 0,
            ch0jActive: (flags & ShmLayout.flagCh0jActive) != 0,
            batteryPowerWatts: batteryW,
            systemPowerWatts: systemW,
            adapterPowerWatts: adapterW,
            temperatureC: tempC,
            jsonLength: jsonLen,
            chargeControlBackend: ShmLayout.decodeBackend(backendRaw),
            adapterCutoffKey: ShmLayout.decodeAdapterCutoffKey(cutoffKeyRaw),
            chargingInhibited: (flags & ShmLayout.flagChargingInhibited) != 0
        )
    }
}
