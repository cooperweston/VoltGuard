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

/// Non-blocking, event-driven (kqueue via DispatchSourceRead) keep-alive Unix domain socket IPC server.
/// Supports both persistent connections (VoltGuardApp, multi-command CLI) and one-shot connections.
final class IPCServer: @unchecked Sendable {
    private static let maxRequestBytes = 256 * 1024
    private static let maxOutboundBytes = 1024 * 1024
    private static let maxClients = 64

    private let socketPath: String
    private let handler: @Sendable (IPCCommand) -> Data
    private let ioQueue = DispatchQueue(label: "com.voltguard.daemon.ipc.io", qos: .userInteractive)

    private var serverFd: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: ClientConnection] = [:]
    private var running = false

    private final class ClientConnection {
        let fd: Int32
        let peerUid: uid_t
        let peerGid: gid_t
        let isRootOrAdmin: Bool
        var readSource: DispatchSourceRead?
        var writeSource: DispatchSourceWrite?
        var writeSourceResumed = false
        var activeSources = 0
        var readBuffer = Data()
        var writeBuffer = Data()
        var closeAfterWrite = false
        var fdClosed = false

        init(fd: Int32, peerUid: uid_t, peerGid: gid_t, isRootOrAdmin: Bool) {
            self.fd = fd
            self.peerUid = peerUid
            self.peerGid = peerGid
            self.isRootOrAdmin = isRootOrAdmin
            self.readBuffer.reserveCapacity(512)
            self.writeBuffer.reserveCapacity(2048)
        }
    }

    private static func activeConsoleUid() -> uid_t? {
        var st = stat()
        guard stat("/dev/console", &st) == 0 else { return nil }
        return st.st_uid
    }

    private static func checkRootOrAdmin(uid: uid_t, gid: gid_t) -> Bool {
        if uid == 0 || gid == 80 { return true } // root or macOS admin group

        var pwd = passwd()
        var resultPtr: UnsafeMutablePointer<passwd>?
        var bufLen = sysconf(_SC_GETPW_R_SIZE_MAX)
        if bufLen <= 0 { bufLen = 16384 }
        var strBuf = [CChar](repeating: 0, count: bufLen)
        let rc = strBuf.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return getpwuid_r(uid, &pwd, base, buf.count, &resultPtr)
        }
        guard rc == 0, let pw = resultPtr, let pwName = pw.pointee.pw_name else { return false }

        var ngroups: Int32 = 32
        var groups = [Int32](repeating: 0, count: Int(ngroups))
        var status = groups.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return getgrouplist(pwName, Int32(pw.pointee.pw_gid), base, &ngroups)
        }
        if status < 0 && ngroups > Int32(groups.count) {
            groups = [Int32](repeating: 0, count: Int(ngroups))
            status = groups.withUnsafeMutableBufferPointer { buf -> Int32 in
                guard let base = buf.baseAddress else { return -1 }
                return getgrouplist(pwName, Int32(pw.pointee.pw_gid), base, &ngroups)
            }
        }
        let checkCount = min(Int(ngroups), groups.count)
        for i in 0..<checkCount {
            if groups[i] == 80 { return true }
        }
        return false
    }

    private static func isAuthorizedForMutation(_ conn: ClientConnection) -> Bool {
        if conn.isRootOrAdmin { return true }
        if let consoleUid = activeConsoleUid(), conn.peerUid == consoleUid { return true }
        return false
    }

    init(
        socketPath: String = VoltGuardPaths.socketPath,
        handler: @escaping @Sendable (IPCCommand) -> Data
    ) {
        self.socketPath = socketPath
        self.handler = handler
    }

    func start() throws {
        _ = unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCServerError.socketCreateFailed(errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Make listening socket non-blocking for kqueue DispatchSourceRead
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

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

        ioQueue.sync {
            self.serverFd = fd
            self.running = true

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
            source.setEventHandler { [weak self] in
                self?.acceptPendingClients()
            }
            source.setCancelHandler {
                close(fd)
            }
            self.acceptSource = source
            source.resume()
        }

        DaemonLogger.info("IPC server listening on \(socketPath) (mode 0666, kqueue keep-alive)")
    }

    func stop() {
        ioQueue.sync {
            guard running else { return }
            running = false

            let activeFds = Array(clients.keys)
            for fd in activeFds {
                closeClient(fd)
            }

            if let source = acceptSource {
                acceptSource = nil
                if serverFd >= 0 {
                    Darwin.shutdown(serverFd, SHUT_RDWR)
                    serverFd = -1
                }
                source.cancel()
            } else if serverFd >= 0 {
                Darwin.shutdown(serverFd, SHUT_RDWR)
                close(serverFd)
                serverFd = -1
            }
        }

        _ = unlink(socketPath)
        DaemonLogger.info("IPC server stopped and unlinked \(socketPath)")
    }

    // MARK: - ioQueue-only Methods

    private func acceptPendingClients() {
        guard running, serverFd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(serverFd, sa, &clientLen)
                }
            }

            if clientFd < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                if err == EINTR { continue }
                if running {
                    DaemonLogger.warn("IPC accept() error: \(String(cString: strerror(err)))")
                }
                break
            }

            if clients.count >= Self.maxClients {
                close(clientFd)
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let cflags = fcntl(clientFd, F_GETFL, 0)
            if cflags >= 0 {
                _ = fcntl(clientFd, F_SETFL, cflags | O_NONBLOCK)
            }

            var peerUid: uid_t = uid_t.max
            var peerGid: gid_t = gid_t.max
            if getpeereid(clientFd, &peerUid, &peerGid) != 0 {
                DaemonLogger.warn("IPC getpeereid() failed for fd \(clientFd); closing client")
                close(clientFd)
                continue
            }

            let conn = ClientConnection(
                fd: clientFd,
                peerUid: peerUid,
                peerGid: peerGid,
                isRootOrAdmin: Self.checkRootOrAdmin(uid: peerUid, gid: peerGid)
            )
            let readSource = DispatchSource.makeReadSource(fileDescriptor: clientFd, queue: ioQueue)
            readSource.setEventHandler { [weak self, weak conn] in
                guard let self, let conn else { return }
                self.handleClientReadable(conn)
            }
            conn.activeSources += 1
            readSource.setCancelHandler {
                conn.activeSources -= 1
                if conn.activeSources == 0 && !conn.fdClosed {
                    conn.fdClosed = true
                    close(clientFd)
                }
            }
            conn.readSource = readSource
            clients[clientFd] = conn
            readSource.resume()
        }
    }

    private func handleClientReadable(_ conn: ClientConnection) {
        let fd = conn.fd
        var hitEOF = false
        var shouldClose = false

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4096) { buffer in
            while true {
                let n = Darwin.read(fd, buffer.baseAddress!, buffer.count)
                if n > 0 {
                    conn.readBuffer.append(buffer.baseAddress!, count: n)
                    // Extract complete newline-delimited frames incrementally so coalesced frames
                    // are processed cleanly and buffer size is bounded per frame.
                    while let nlIndex = conn.readBuffer.firstIndex(of: 0x0A) {
                        let lineData = Data(conn.readBuffer[conn.readBuffer.startIndex..<nlIndex])
                        conn.readBuffer.removeSubrange(conn.readBuffer.startIndex...nlIndex)
                        if !lineData.isEmpty {
                            if !processLine(lineData, conn: conn) {
                                shouldClose = true
                                break
                            }
                        }
                    }
                    if shouldClose || conn.readBuffer.count > Self.maxRequestBytes {
                        shouldClose = true
                        break
                    }
                } else if n == 0 {
                    hitEOF = true
                    break
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { break }
                    shouldClose = true
                    break
                }
            }
        }

        if !shouldClose && hitEOF {
            // Drain any remaining complete newline-delimited frames first, then at most one trailing fragment
            while let nlIndex = conn.readBuffer.firstIndex(of: 0x0A) {
                let lineData = Data(conn.readBuffer[conn.readBuffer.startIndex..<nlIndex])
                conn.readBuffer.removeSubrange(conn.readBuffer.startIndex...nlIndex)
                if !lineData.isEmpty {
                    if !processLine(lineData, conn: conn) {
                        shouldClose = true
                        break
                    }
                }
            }
            if !shouldClose && !conn.readBuffer.isEmpty {
                let trailing = conn.readBuffer
                conn.readBuffer.removeAll(keepingCapacity: false)
                if !processLine(trailing, conn: conn) {
                    shouldClose = true
                }
            }
            if !shouldClose {
                if conn.writeBuffer.isEmpty {
                    shouldClose = true
                } else {
                    conn.closeAfterWrite = true
                    // Stop monitoring EOF on readSource while writeSource finishes draining the reply.
                    if let rs = conn.readSource {
                        conn.readSource = nil
                        rs.cancel()
                    }
                }
            }
        }

        if shouldClose {
            closeClient(fd)
        }
    }

    @discardableResult
    private func processLine(_ lineData: Data, conn: ClientConnection) -> Bool {
        let payload: Data
        do {
            let command = try VoltGuardCodec.decodeCommand(from: lineData)
            if command.isMutating && !Self.isAuthorizedForMutation(conn) {
                DaemonLogger.warn("Rejected unauthorized mutating IPC command from uid=\(conn.peerUid)")
                let errResp = IPCResponse(ok: false, error: "Unauthorized peer (uid \(conn.peerUid))")
                payload = VoltGuardCodec.encodeResponse(errResp, appendNewline: true)
            } else {
                payload = handler(command)
            }
        } catch {
            let errResp = IPCResponse(ok: false, error: "Invalid IPC command: \(error.localizedDescription)")
            payload = VoltGuardCodec.encodeResponse(errResp, appendNewline: true)
        }

        return enqueueWrite(conn: conn, payload: payload)
    }

    /// Non-blocking outbound write with per-connection buffer + DispatchSourceWrite so a stalled
    /// client can never block `ioQueue` or unrelated IPC clients.
    private func enqueueWrite(conn: ClientConnection, payload: Data) -> Bool {
        guard conn.writeBuffer.count + payload.count <= Self.maxOutboundBytes else {
            return false
        }
        conn.writeBuffer.append(payload)
        return flushWriteBuffer(conn)
    }

    private func flushWriteBuffer(_ conn: ClientConnection) -> Bool {
        while !conn.writeBuffer.isEmpty {
            let n: Int = conn.writeBuffer.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return 0 }
                return Darwin.write(conn.fd, base, conn.writeBuffer.count)
            }
            if n > 0 {
                conn.writeBuffer.removeFirst(n)
            } else if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    armWriteSource(conn)
                    return true
                }
                return false
            } else {
                return false
            }
        }

        disarmWriteSource(conn)
        if conn.closeAfterWrite {
            closeClient(conn.fd)
        }
        return true
    }

    private func armWriteSource(_ conn: ClientConnection) {
        if let ws = conn.writeSource {
            if !conn.writeSourceResumed {
                ws.resume()
                conn.writeSourceResumed = true
            }
            return
        }
        let ws = DispatchSource.makeWriteSource(fileDescriptor: conn.fd, queue: ioQueue)
        ws.setEventHandler { [weak self, weak conn] in
            guard let self, let conn else { return }
            if !self.flushWriteBuffer(conn) {
                self.closeClient(conn.fd)
            }
        }
        let clientFd = conn.fd
        conn.activeSources += 1
        ws.setCancelHandler {
            conn.activeSources -= 1
            if conn.activeSources == 0 && !conn.fdClosed {
                conn.fdClosed = true
                close(clientFd)
            }
        }
        conn.writeSource = ws
        conn.writeSourceResumed = true
        ws.resume()
    }

    private func disarmWriteSource(_ conn: ClientConnection) {
        if let ws = conn.writeSource, conn.writeSourceResumed {
            ws.suspend()
            conn.writeSourceResumed = false
        }
    }

    private func closeClient(_ fd: Int32) {
        if let conn = clients.removeValue(forKey: fd) {
            let hadSources = (conn.writeSource != nil || conn.readSource != nil || conn.activeSources > 0)
            if let ws = conn.writeSource {
                conn.writeSource = nil
                if !conn.writeSourceResumed {
                    ws.resume()
                    conn.writeSourceResumed = true
                }
                ws.cancel()
            }
            if let rs = conn.readSource {
                conn.readSource = nil
                rs.cancel()
            }
            if !hadSources && !conn.fdClosed {
                conn.fdClosed = true
                close(fd)
            }
        }
    }
}
