import Foundation
import VoltGuardCore

enum UpdateInstaller {
    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    // The package stops VoltGuard during preinstall. An independent process
    // owns the authorization dialog and waits for the installer to finish.
    static func install(_ update: ReleaseUpdateInfo) async throws {
        let package = try await UpdatePackage.download(update)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("voltguard-update-\(UUID().uuidString).pkg")
        try package.data.write(to: file, options: .withoutOverwriting)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }

        let policy = UpdatePackage.defaultSignaturePolicy()
        _ = try UpdatePackage.verifyPackageSignature(at: file, policy: policy)

        let requiredTeamID: String?
        if case .requireTeamID(let teamID) = policy {
            requiredTeamID = teamID
        } else {
            requiredTeamID = nil
        }

        let commandText = try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(
            sourcePackagePath: file.path,
            sha256Digest: package.digest,
            requiredTeamID: requiredTeamID
        )

        let (exitCode, stderrText) = try await runOsascript(commandText: commandText)
        guard exitCode == 0 else {
            let trimmed = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("-128") || trimmed.localizedCaseInsensitiveContains("user canceled") {
                throw NSError(
                    domain: "VoltGuard.Update",
                    code: Int(exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "Installation was cancelled."]
                )
            }
            let message = trimmed.isEmpty
                ? "Installation failed. Try again or check the macOS installer log."
                : "Installation failed: \(trimmed)"
            throw NSError(
                domain: "VoltGuard.Update",
                code: Int(exitCode),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    private static func runOsascript(commandText: String) async throws -> (status: Int32, stderr: String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript, commandText]

            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = Pipe()

            let stderrBox = DataBox()
            let group = DispatchGroup()
            group.enter()
            group.enter()

            DispatchQueue.global(qos: .userInitiated).async {
                let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                stderrBox.set(data)
                group.leave()
            }

            process.terminationHandler = { _ in
                group.leave()
            }

            group.notify(queue: .global(qos: .userInitiated)) {
                let errText = String(decoding: stderrBox.get(), as: UTF8.self)
                continuation.resume(returning: (process.terminationStatus, errText))
            }

            do {
                try process.run()
            } catch {
                // Ensure continuation resumes even if spawn fails.
                process.terminationHandler = nil
                try? stderrPipe.fileHandleForWriting.close()
                group.leave()
                continuation.resume(throwing: error)
            }
        }
    }

    private static let appleScript = #"""
    on run argv
        do shell script (item 1 of argv) with prompt "VoltGuard needs permission to update the app, command-line tool and background service." with administrator privileges
    end run
    """#
}
