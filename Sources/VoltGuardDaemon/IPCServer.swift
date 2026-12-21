import Foundation
import VoltGuardCore

enum IPCServerError: Error, LocalizedError {
    case socketCreateFailed(Int32)
    case socketPathTooLong(String)
    case bindFailed(Int32, String)
    case listenFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .socketCreateFailed(let code):
            return "socket() failed: \(String(cString: strerror(code))) (errno \(code))"
        case .socketPathTooLong(let path):
            return "Socket path exceeds sun_path limit: \(path)"
        case .bindFailed(let code, let path):
            return "bind(\(path)) failed: \(String(cString: strerror(code))) (errno \(code))"
        case .listenFailed(let code):
            return "listen() failed: \(String(cString: strerror(code))) (errno \(code))"
        }
    }
}

/// Unix domain socket IPC server matching VoltGuardIPCClient's newline-delimited JSON protocol.
final class IPCServer: @unchecked Sendable {
    private static let maxRequestBytes = 256 * 1024

    private let socketPath: String
    private let handler: @Sendable (IPCCommand) -> IPCResponse
    private let acceptQueue = DispatchQueue(label: "com.voltguard.daemon.ipc.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.voltguard.daemon.ipc.clients", qos: .userInitiated, attributes: .concurrent)

    private let lock = NSLock()
    private var serverFd: Int32 = -1
    private var running = false

    init(
        socketPath: String = VoltGuardPaths.socketPath,
        handler: @escaping @Sendable (IPCCommand) -> IPCResponse
    ) {
        self.socketPath = socketPath
        self.handler = handler
    }

    func start() throws {
        // Remove stale socket if left behind from an unclean exit.
        _ = unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCServerError.socketCreateFailed(errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(fd)
            throw IPCServerError.socketPathTooLong(socketPath)
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for i in 0..<pathBytes.count {
                    dest[i] = pathBytes[i]
                }
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw IPCServerError.bindFailed(err, socketPath)
        }

        // Allow non-root Menu Bar app and voltguard CLI to connect seamlessly.
        if chmod(socketPath, 0o666) != 0 {
            DaemonLogger.warn("chmod 0666 \(socketPath) failed: \(String(cString: strerror(errno)))")
        }

        guard listen(fd, 32) == 0 else {
            let err = errno
            close(fd)
            _ = unlink(socketPath)
            throw IPCServerError.listenFailed(err)
        }

        lock.lock()
        self.serverFd = fd
        self.running = true
        lock.unlock()

        DaemonLogger.info("IPC server listening on \(socketPath) (mode 0666)")

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFd: fd)
        }
    }

    func stop() {
        lock.lock()
        running = false
        let fd = serverFd
        serverFd = -1
        lock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        _ = unlink(socketPath)
        DaemonLogger.info("IPC server stopped and unlinked \(socketPath)")
    }

    private func acceptLoop(listenFd: Int32) {
        while true {
            lock.lock()
            let isRunning = running
            lock.unlock()
            if !isRunning { break }

            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFd, sa, &clientLen)
                }
            }

            if clientFd < 0 {
                let err = errno
                if err == EINTR { continue }
                lock.lock()
                let stillRunning = running
                lock.unlock()
                if !stillRunning { break }
                DaemonLogger.warn("IPC accept() error: \(String(cString: strerror(err)))")
                usleep(50_000)
                continue
            }

            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFd)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var requestData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while requestData.count < Self.maxRequestBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                requestData.append(buffer, count: n)
                if let nlIndex = requestData.firstIndex(of: 0x0A) {
                    requestData = requestData.prefix(upTo: nlIndex)
                    break
                }
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return
            }
        }

        guard !requestData.isEmpty else { return }

        let response: IPCResponse
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let command = try decoder.decode(IPCCommand.self, from: requestData)
            response = handler(command)
        } catch {
            response = IPCResponse(ok: false, error: "Invalid IPC command: \(error.localizedDescription)")
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var payload = try? encoder.encode(response) else { return }
        payload.append(0x0A)

        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let n = Darwin.write(fd, base.advanced(by: written), payload.count - written)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                written += n
            }
        }
    }
}
