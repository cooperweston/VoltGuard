import Foundation

public enum DaemonLogger {
    private static let lock = NSLock()
    private nonisolated(unsafe) static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func info(_ message: String) {
        log(level: "INFO", message: message, toStderr: false)
    }

    public static func warn(_ message: String) {
        log(level: "WARN", message: message, toStderr: false)
    }

    public static func error(_ message: String) {
        log(level: "ERROR", message: message, toStderr: true)
    }

    private static func log(level: String, message: String, toStderr: Bool) {
        lock.lock()
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [voltguardd] [\(level)] \(message)\n"
        if toStderr {
            fputs(line, stderr)
            fflush(stderr)
        } else {
            fputs(line, stdout)
            fflush(stdout)
        }
        lock.unlock()
    }
}
