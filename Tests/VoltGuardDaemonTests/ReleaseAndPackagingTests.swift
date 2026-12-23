import Foundation
import XCTest
@testable import VoltGuardCore

final class ReleaseAndPackagingTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VoltGuardDaemonTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func runProcess(
        _ executable: String,
        arguments: [String],
        cwd: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd ?? repoRoot
        if let environment {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in environment { env[k] = v }
            process.environment = env
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testAllShellScriptsPassBashSyntaxCheck() throws {
        let scriptsDir = repoRoot.appendingPathComponent("scripts")
        let files = try FileManager.default.contentsOfDirectory(at: scriptsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sh" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty)

        for script in files {
            let result = try runProcess("/bin/bash", arguments: ["-n", script.path])
            XCTAssertEqual(result.exitCode, 0, "bash -n failed for \(script.lastPathComponent): \(result.output)")
        }
    }

    func testPrepareReleasePythonCompilesCleanlyWithoutBytecodePollutingRepo() throws {
        let script = repoRoot.appendingPathComponent("scripts/prepare-release.py").path
        let outPyc = FileManager.default.temporaryDirectory
            .appendingPathComponent("vg-prepare-\(UUID().uuidString).pyc").path
        defer { try? FileManager.default.removeItem(atPath: outPyc) }

        let result = try runProcess(
            "/usr/bin/python3",
            arguments: ["-B", "-c", "import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)", script, outPyc]
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
    }

    func testReleaseScriptsHelpAndUnknownOptionExitCodes() throws {
        let scripts = [
            "install.sh",
            "package-release.sh",
            "uninstall.sh",
            "remote-install.sh",
            "remote-uninstall.sh",
        ]
        for name in scripts {
            let path = repoRoot.appendingPathComponent("scripts/\(name)").path
            let help = try runProcess("/bin/bash", arguments: [path, "--help"])
            XCTAssertEqual(help.exitCode, 0, "--help failed for \(name): \(help.output)")

            let unknown = try runProcess("/bin/bash", arguments: [path, "--unknown-flag-test"])
            XCTAssertEqual(unknown.exitCode, 2, "Expected exit 2 for unknown flag in \(name), got \(unknown.exitCode): \(unknown.output)")
        }
    }

    func testPrepareReleaseCheckModeInTemporaryGitRepo() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoltGuardPrepareRelease-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources/VoltGuardCore"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelsURL = dir.appendingPathComponent("Sources/VoltGuardCore/Models.swift")
        let changelogURL = dir.appendingPathComponent("CHANGELOG.md")
        let scriptPath = repoRoot.appendingPathComponent("scripts/prepare-release.py").path

        func git(_ args: String...) throws {
            let r = try runProcess("/usr/bin/git", arguments: args, cwd: dir)
            XCTAssertEqual(r.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(r.output)")
        }

        try git("init", "-b", "main")
        try git("config", "user.name", "Test")
        try git("config", "user.email", "test@example.com")

        try Data("public enum VoltGuardPaths { public static let version = \"1.3.0\" }\n".utf8).write(to: modelsURL)
        try Data("# Changelog\n\n## [1.3.0] - 2026-12-01\n- Initial\n".utf8).write(to: changelogURL)
        try git("add", ".")
        try git("commit", "-m", "v1.3.0")
        try git("tag", "v1.3.0")
        let baseSHA = try runProcess("/usr/bin/git", arguments: ["rev-parse", "HEAD"], cwd: dir).output.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Unchanged version -> exit 0, empty output
        let same = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "check"], cwd: dir)
        XCTAssertEqual(same.exitCode, 0, same.output)
        XCTAssertTrue(same.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // 2. Bump to 1.4.0 without changelog -> fails
        try Data("public enum VoltGuardPaths { public static let version = \"1.4.0\" }\n".utf8).write(to: modelsURL)
        try git("commit", "-am", "bump without changelog")
        let missingLog = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "check"], cwd: dir)
        XCTAssertNotEqual(missingLog.exitCode, 0)
        XCTAssertTrue(missingLog.output.contains("CHANGELOG.md"), missingLog.output)

        // 3. Add changelog for 1.4.0 -> passes
        try Data("# Changelog\n\n## [1.4.0] - 2026-12-23\n- Feature\n\n## [1.3.0] - 2026-12-01\n- Initial\n".utf8).write(to: changelogURL)
        try git("commit", "-am", "add changelog")
        let valid = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "check"], cwd: dir)
        XCTAssertEqual(valid.exitCode, 0, valid.output)

        // 4. Non-increasing version (1.2.0) -> fails
        try Data("public enum VoltGuardPaths { public static let version = \"1.2.0\" }\n".utf8).write(to: modelsURL)
        try git("commit", "-am", "downgrade")
        let downgrade = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "check"], cwd: dir)
        XCTAssertNotEqual(downgrade.exitCode, 0)
        XCTAssertTrue(downgrade.output.contains("must be newer"), downgrade.output)

        // 5. Prerelease version -> fails
        try Data("public enum VoltGuardPaths { public static let version = \"1.4.0-beta.1\" }\n".utf8).write(to: modelsURL)
        try git("commit", "-am", "prerelease")
        let prerelease = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "check"], cwd: dir)
        XCTAssertNotEqual(prerelease.exitCode, 0)
        XCTAssertTrue(prerelease.output.contains("stable X.Y.Z"), prerelease.output)

        // 6. Invalid mode / missing args -> fails
        let badMode = try runProcess("/usr/bin/python3", arguments: ["-B", scriptPath, baseSHA, "branch"], cwd: dir)
        XCTAssertNotEqual(badMode.exitCode, 0)
    }

    func testModelsVersionExtractionParityAcrossScriptsAndWorkflow() throws {
        let modelsText = try String(contentsOf: repoRoot.appendingPathComponent("Sources/VoltGuardCore/Models.swift"), encoding: .utf8)
        XCTAssertTrue(modelsText.contains("public static let version = \"\(VoltGuardPaths.version)\""))

        let pathsToCheck = [
            "scripts/install.sh",
            "scripts/package-release.sh",
            "scripts/prepare-release.py",
            ".github/workflows/release.yml",
        ]
        for rel in pathsToCheck {
            let content = try String(contentsOf: repoRoot.appendingPathComponent(rel), encoding: .utf8)
            XCTAssertTrue(content.contains("Sources/VoltGuardCore/Models.swift"), "\(rel) should reference Models.swift")
            XCTAssertTrue(content.contains(#"public static let version = ""#), "\(rel) should match VoltGuardPaths.version declaration")
        }
    }
}
