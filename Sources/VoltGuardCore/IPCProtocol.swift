import Foundation

public enum IPCCommand: Codable, Sendable, Equatable {
    case getStatus
    case updateConfig(VoltGuardConfig)
    case setChargeLimit(Int)
    case setTopUp(Bool)
    case setPauseCharging(Bool)
    case startDischarge(Int)
    case stopDischarge
    case startCalibration(holdSeconds: Int)
    case stopCalibration
    case resetToDefaults
    case probeHardware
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

/// Thread-safe synchronous Unix domain socket client for VoltGuardApp and VoltGuardCLI.
public struct VoltGuardIPCClient: Sendable {
    public let socketPath: String

    public init(socketPath: String = VoltGuardPaths.socketPath) {
        self.socketPath = socketPath
    }

    public func send(_ command: IPCCommand, timeoutSeconds: Double = 3.0) throws -> IPCResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketCreationFailed(errno)
        }
        defer { close(fd) }

        var tv = timeval(
            tv_sec: Int(timeoutSeconds),
            tv_usec: __darwin_suseconds_t((timeoutSeconds - floor(timeoutSeconds)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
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
            throw IPCError.connectionFailed("\(errStr) (\(socketPath))")
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var payload = try encoder.encode(command)
        payload.append(0x0A) // newline delimiter

        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let n = Darwin.write(fd, base.advanced(by: written), payload.count - written)
                if n <= 0 {
                    throw IPCError.sendFailed(String(cString: strerror(errno)))
                }
                written += n
            }
        }

        var responseData = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                responseData.append(buffer, count: n)
                if let nlIndex = responseData.firstIndex(of: 0x0A) {
                    responseData = responseData.prefix(upTo: nlIndex)
                    break
                }
            } else if n == 0 {
                break
            } else {
                throw IPCError.receiveFailed(String(cString: strerror(errno)))
            }
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(IPCResponse.self, from: responseData)
        } catch {
            throw IPCError.decodingFailed("\(error.localizedDescription)")
        }
    }
}
