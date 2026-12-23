import Foundation

public enum IPCCommand: Codable, Sendable, Equatable {
    case getStatus
    case getMenuBarStatus
    case getMenuBarPowerStatus
    case updateConfig(VoltGuardConfig)
    case patchConfig(ConfigPatch)
    case upsertSchedule(ChargeSchedule)
    case toggleSchedule(id: UUID, enabled: Bool)
    case deleteSchedule(id: UUID)
    case setChargeLimit(Int)
    case setTopUp(Bool)
    case setPauseCharging(Bool)
    case startDischarge(Int)
    case stopDischarge
    case startCalibration(holdSeconds: Int)
    case stopCalibration
    case resetToDefaults
    case probeHardware

    /// True for read-only commands that are safe to retry transparently if a keep-alive socket reconnects.
    public var isIdempotentRead: Bool {
        switch self {
        case .getStatus, .getMenuBarStatus, .getMenuBarPowerStatus, .probeHardware:
            return true
        default:
            return false
        }
    }

    /// True for commands that mutate daemon configuration or hardware state (require peer authorization).
    public var isMutating: Bool {
        switch self {
        case .getStatus, .getMenuBarStatus, .getMenuBarPowerStatus:
            return false
        default:
            return true
        }
    }
}

public struct IPCResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var error: String?
    public var status: DaemonStatus?
    public var message: String?

    public init(ok: Bool, error: String? = nil, status: DaemonStatus? = nil, message: String? = nil) {
        self.ok = ok
        self.error = error
        self.status = status
        self.message = message
    }
}

public enum IPCError: Error, LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case connectionFailed(String)
    case sendFailed(String)
    case receiveFailed(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Failed to create Unix socket (errno \(code))"
        case .connectionFailed(let msg):
            return "Cannot connect to voltguardd daemon: \(msg)"
        case .sendFailed(let msg):
            return "IPC send failed: \(msg)"
        case .receiveFailed(let msg):
            return "IPC receive failed: \(msg)"
        case .decodingFailed(let msg):
            return "IPC decode failed: \(msg)"
        }
    }
}

// MARK: - Low-level Unix Socket Helpers

public extension Data {
    mutating func consumeLeadingBytes(_ count: Int, compactThreshold: Int = 4096) {
        guard count > 0 else { return }
        if count >= self.count {
            self = Data()
            return
        }
        removeFirst(count)
        if startIndex >= compactThreshold {
            self = Data(self)
        }
    }

    mutating func popNewlineFrame(compactThreshold: Int = 4096) -> Data? {
        guard let nlIndex = firstIndex(of: 0x0A) else { return nil }
        let frame = Data(self[startIndex..<nlIndex])
        let consumed = distance(from: startIndex, to: nlIndex) + 1
        consumeLeadingBytes(consumed, compactThreshold: compactThreshold)
        return frame
    }
}

private func openUnixSocket(path: String, timeoutSeconds: Double) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw IPCError.socketCreationFailed(errno)
    }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var tv = timeval(
        tv_sec: Int(timeoutSeconds),
        tv_usec: __darwin_suseconds_t((timeoutSeconds - floor(timeoutSeconds)) * 1_000_000)
    )
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = path.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count <= maxLen else {
        close(fd)
        throw IPCError.connectionFailed("Socket path too long")
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
            for i in 0..<pathBytes.count {
                dest[i] = pathBytes[i]
            }
        }
    }

    let connectResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectResult == 0 else {
        let errStr = String(cString: strerror(errno))
        close(fd)
        throw IPCError.connectionFailed("\(errStr) (\(path))")
    }

    return fd
}

private func writeAll(fd: Int32, payload: Data) throws -> Int {
    var totalWritten = 0
    try payload.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return }
        var written = 0
        while written < payload.count {
            let n = Darwin.write(fd, base.advanced(by: written), payload.count - written)
            if n < 0 {
                if errno == EINTR { continue }
                throw IPCError.sendFailed(String(cString: strerror(errno)))
            }
            if n == 0 {
                throw IPCError.sendFailed("Connection closed by peer")
            }
            written += n
            totalWritten = written
        }
    }
    return totalWritten
}

private func readLine(fd: Int32, leftover: inout Data) throws -> Data {
    if let line = leftover.popNewlineFrame() {
        return line
    }

    var responseData = leftover
    leftover.removeAll(keepingCapacity: true)
    responseData.reserveCapacity(2048)

    return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8192) { buffer in
        while true {
            let n = Darwin.read(fd, buffer.baseAddress!, buffer.count)
            if n > 0 {
                let slice = UnsafeBufferPointer(start: buffer.baseAddress!, count: n)
                if let nlOffset = slice.firstIndex(of: 0x0A) {
                    if nlOffset > 0 {
                        responseData.append(buffer.baseAddress!, count: nlOffset)
                    }
                    let trailingStart = nlOffset + 1
                    if trailingStart < n {
                        leftover.append(buffer.baseAddress!.advanced(by: trailingStart), count: n - trailingStart)
                    }
                    return responseData
                } else {
                    responseData.append(buffer.baseAddress!, count: n)
                }
            } else if n == 0 {
                if !responseData.isEmpty {
                    return responseData
                }
                throw IPCError.receiveFailed("Connection closed by daemon")
            } else {
                if errno == EINTR { continue }
                throw IPCError.receiveFailed(String(cString: strerror(errno)))
            }
        }
    }
}

/// Thread-safe one-shot Unix domain socket client for VoltGuardCLI and external callers.
public struct VoltGuardIPCClient: Sendable {
    public let socketPath: String

    public init(socketPath: String = VoltGuardPaths.socketPath) {
        self.socketPath = socketPath
    }

    public func send(_ command: IPCCommand, timeoutSeconds: Double = 3.0) throws -> IPCResponse {
        let fd = try openUnixSocket(path: socketPath, timeoutSeconds: timeoutSeconds)
        defer { close(fd) }

        let payload: Data
        do {
            payload = try VoltGuardCodec.encodeCommandLine(command)
        } catch {
            throw IPCError.sendFailed(error.localizedDescription)
        }
        _ = try writeAll(fd: fd, payload: payload)

        var leftover = Data()
        let responseData = try readLine(fd: fd, leftover: &leftover)

        do {
            return try VoltGuardCodec.decodeResponse(from: responseData)
        } catch {
            throw IPCError.decodingFailed("\(error.localizedDescription)")
        }
    }
}

/// Persistent keep-alive Unix domain socket client that eliminates per-request socket/connect/accept/close
/// overhead for `VoltGuardApp` and multi-step CLI commands. Automatically reconnects on stale sockets
/// without blindly replaying non-idempotent mutations after write completion.
public final class VoltGuardIPCConnection: @unchecked Sendable {
    public let socketPath: String
    private let timeoutSeconds: Double
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var leftover = Data()

    public init(socketPath: String = VoltGuardPaths.socketPath, timeoutSeconds: Double = 3.0) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    deinit {
        closeConnection()
    }

    public func closeConnection() {
        lock.lock()
        closeLocked()
        lock.unlock()
    }

    private func closeLocked() {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        leftover.removeAll(keepingCapacity: true)
    }

    public func send(_ command: IPCCommand) throws -> IPCResponse {
        lock.lock()
        defer { lock.unlock() }

        let payload: Data
        do {
            payload = try VoltGuardCodec.encodeCommandLine(command)
        } catch {
            throw IPCError.sendFailed(error.localizedDescription)
        }
        let hadOpenConnection = (fd >= 0)

        for attempt in 0..<2 {
            if fd < 0 {
                fd = try openUnixSocket(path: socketPath, timeoutSeconds: timeoutSeconds)
                leftover.removeAll(keepingCapacity: true)
            }

            var writeCompleted = false
            do {
                _ = try writeAll(fd: fd, payload: payload)
                writeCompleted = true
                let responseData = try readLine(fd: fd, leftover: &leftover)
                do {
                    return try VoltGuardCodec.decodeResponse(from: responseData)
                } catch {
                    closeLocked()
                    throw IPCError.decodingFailed("\(error.localizedDescription)")
                }
            } catch let ipcErr as IPCError {
                closeLocked()
                // Only auto-retry on a fresh socket if the command is a read OR the stale connection
                // failed before the request was written. Never silently replay a mutation whose reply
                // was lost after the daemon may already have executed it.
                let safeToRetry = command.isIdempotentRead || !writeCompleted
                if attempt == 0 && hadOpenConnection && safeToRetry {
                    continue
                }
                throw ipcErr
            } catch {
                closeLocked()
                throw error
            }
        }

        throw IPCError.connectionFailed("Failed to send IPC command")
    }
}
