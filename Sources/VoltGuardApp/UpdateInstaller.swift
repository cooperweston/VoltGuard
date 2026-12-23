import Foundation
import VoltGuardCore

enum UpdateInstaller {
    // The package stops VoltGuard during preinstall. An independent process
    // owns the authorization dialog and waits for the installer to finish.
    static func install(_ update: ReleaseUpdateInfo) async throws {
        let package = try await UpdatePackage.download(update)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pkg")
        try package.data.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, file.path, package.digest]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "VoltGuard.Update", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "Installation was cancelled or failed. Try again or check the macOS installer log."])
        }
    }

    private static let script = #"""
    on run argv
        set pkg to quoted form of (item 1 of argv)
        set digest to quoted form of (item 2 of argv)
        set commandText to "set -eu
    dir=$(/usr/bin/mktemp -d /private/var/tmp/voltguard.XXXXXXXX)
    trap '/bin/rm -rf \"$dir\"' EXIT
    cd \"$dir\"
    /bin/cat " & pkg & " > update.pkg
    echo " & digest & " ' update.pkg' | /usr/bin/shasum -a 256 -c -
    /usr/sbin/installer -pkg \"$dir/update.pkg\" -target /"
        do shell script commandText with prompt "VoltGuard needs permission to update the app, command-line tool and background service." with administrator privileges
        do shell script "/bin/rm -f " & pkg
    end run
    """#
}
