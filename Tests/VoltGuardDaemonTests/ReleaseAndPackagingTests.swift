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

    func testReleaseWorkflowJobGraphAndConditions() throws {
        let workflow = try String(contentsOf: repoRoot.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)

        let validateBlock = try extractJobBlock("validate", in: workflow)
        let tagReleaseBlock = try extractJobBlock("tag-release", in: workflow)
        let buildBlock = try extractJobBlock("build", in: workflow)
        let publishBlock = try extractJobBlock("publish", in: workflow)

        XCTAssertTrue(validateBlock.contains("contents: read"))
        XCTAssertTrue(validateBlock.contains("persist-credentials: false"))
        XCTAssertTrue(tagReleaseBlock.contains("github.event_name == 'push' && github.ref == 'refs/heads/main'"))
        XCTAssertTrue(buildBlock.contains("contents: read"))
        XCTAssertTrue(buildBlock.contains("persist-credentials: false"))
        XCTAssertTrue(buildBlock.contains("needs: [validate, tag-release]"))
        XCTAssertTrue(publishBlock.contains("needs: [tag-release, build]"))

        struct JobContext {
            var eventName: String
            var ref: String
            var cancelled: Bool = false
            var validateResult: String = "skipped"
            var tagReleaseResult: String = "skipped"
            var tagOutput: String = ""
            var buildResult: String = "skipped"
        }

        // Mirrors GitHub Actions scheduling rules for the exact conditions in release.yml.
        func shouldRunValidate(_ ctx: JobContext) -> Bool {
            ctx.eventName == "pull_request" || ctx.eventName == "workflow_dispatch"
        }
        func shouldRunTagRelease(_ ctx: JobContext) -> Bool {
            ctx.eventName == "push" && ctx.ref == "refs/heads/main"
        }
        func shouldRunBuild(_ ctx: JobContext) -> Bool {
            guard buildBlock.contains("always() && !cancelled()") else { return false }
            guard buildBlock.contains("needs.validate.result == 'success'") else { return false }
            guard buildBlock.contains("needs.tag-release.result == 'success' && needs.tag-release.outputs.tag != ''") else { return false }
            guard !ctx.cancelled else { return false }
            return (
                ((ctx.eventName == "pull_request" || ctx.eventName == "workflow_dispatch") && ctx.validateResult == "success") ||
                (ctx.eventName == "push" && ctx.ref.hasPrefix("refs/tags/v")) ||
                (ctx.eventName == "push" && ctx.ref == "refs/heads/main" && ctx.tagReleaseResult == "success" && !ctx.tagOutput.isEmpty)
            )
        }
        func shouldRunPublish(_ ctx: JobContext) -> Bool {
            // Without always(), GitHub Actions implicitly requires every `needs` job to be `success`,
            // which previously skipped `publish` on manual `v*` tag pushes because `tag-release` is skipped.
            guard publishBlock.contains("always() && !cancelled()") else { return false }
            guard publishBlock.contains("needs.build.result == 'success'") else { return false }
            guard publishBlock.contains("startsWith(github.ref, 'refs/tags/v')") else { return false }
            guard publishBlock.contains("github.ref == 'refs/heads/main' && needs.tag-release.result == 'success' && needs.tag-release.outputs.tag != ''") else { return false }
            guard !ctx.cancelled else { return false }
            return (
                ctx.eventName == "push" &&
                ctx.buildResult == "success" &&
                (
                    ctx.ref.hasPrefix("refs/tags/v") ||
                    (ctx.ref == "refs/heads/main" && ctx.tagReleaseResult == "success" && !ctx.tagOutput.isEmpty)
                )
            )
        }

        // 1. Manual v* tag push + build succeeds -> publish runs
        let manualTagOk = JobContext(eventName: "push", ref: "refs/tags/v1.4.0", buildResult: "success")
        XCTAssertFalse(shouldRunValidate(manualTagOk))
        XCTAssertFalse(shouldRunTagRelease(manualTagOk))
        XCTAssertTrue(shouldRunBuild(manualTagOk))
        XCTAssertTrue(shouldRunPublish(manualTagOk))

        // 2. Manual v* tag push + build fails -> publish skipped
        let manualTagFail = JobContext(eventName: "push", ref: "refs/tags/v1.4.0", buildResult: "failure")
        XCTAssertFalse(shouldRunPublish(manualTagFail))

        // 3. main push with version bump + build succeeds -> publish runs
        let mainBumpOk = JobContext(eventName: "push", ref: "refs/heads/main", tagReleaseResult: "success", tagOutput: "v1.4.0", buildResult: "success")
        XCTAssertTrue(shouldRunTagRelease(mainBumpOk))
        XCTAssertTrue(shouldRunBuild(mainBumpOk))
        XCTAssertTrue(shouldRunPublish(mainBumpOk))

        // 4. main push with version bump + build fails -> publish skipped
        let mainBumpFail = JobContext(eventName: "push", ref: "refs/heads/main", tagReleaseResult: "success", tagOutput: "v1.4.0", buildResult: "failure")
        XCTAssertFalse(shouldRunPublish(mainBumpFail))

        // 5. main push without version bump -> build & publish skipped
        let mainNoBump = JobContext(eventName: "push", ref: "refs/heads/main", tagReleaseResult: "success", tagOutput: "", buildResult: "skipped")
        XCTAssertFalse(shouldRunBuild(mainNoBump))
        XCTAssertFalse(shouldRunPublish(mainNoBump))

        // 6. pull_request (validate passes) -> build runs, publish skipped
        let prOk = JobContext(eventName: "pull_request", ref: "refs/pull/42/merge", validateResult: "success", buildResult: "success")
        XCTAssertTrue(shouldRunValidate(prOk))
        XCTAssertTrue(shouldRunBuild(prOk))
        XCTAssertFalse(shouldRunPublish(prOk))

        // 7. pull_request (validate fails) -> build & publish skipped
        let prFail = JobContext(eventName: "pull_request", ref: "refs/pull/42/merge", validateResult: "failure", buildResult: "skipped")
        XCTAssertFalse(shouldRunBuild(prFail))
        XCTAssertFalse(shouldRunPublish(prFail))

        // 8. workflow_dispatch dry run -> validate & build run, publish skipped
        let dryRun = JobContext(eventName: "workflow_dispatch", ref: "refs/heads/main", validateResult: "success", buildResult: "success")
        XCTAssertTrue(shouldRunValidate(dryRun))
        XCTAssertTrue(shouldRunBuild(dryRun))
        XCTAssertFalse(shouldRunPublish(dryRun))

        // 9. Cancelled runs on manual tag or main -> build & publish skipped
        let cancelledTag = JobContext(eventName: "push", ref: "refs/tags/v1.4.0", cancelled: true, buildResult: "success")
        let cancelledMain = JobContext(eventName: "push", ref: "refs/heads/main", cancelled: true, tagReleaseResult: "success", tagOutput: "v1.4.0", buildResult: "success")
        XCTAssertFalse(shouldRunBuild(cancelledTag))
        XCTAssertFalse(shouldRunPublish(cancelledTag))
        XCTAssertFalse(shouldRunBuild(cancelledMain))
        XCTAssertFalse(shouldRunPublish(cancelledMain))
    }

    func testCLIUpdateUsesVerifiedPackagePathAndRejectsUnknownFlags() throws {
        let cliSource = try String(contentsOf: repoRoot.appendingPathComponent("Sources/VoltGuardCLI/main.swift"), encoding: .utf8)
        XCTAssertTrue(cliSource.contains("UpdatePackage.download"))
        XCTAssertTrue(cliSource.contains("UpdatePackage.verifyPackageSignature"))
        XCTAssertTrue(cliSource.contains("UpdateInstallCommandBuilder.buildPrivilegedInstallScript"))
        XCTAssertFalse(cliSource.contains("raw.githubusercontent.com"))
        XCTAssertFalse(cliSource.contains("remote-install.sh"))

        let builtCLI = repoRoot.appendingPathComponent(".build/debug/voltguard")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: builtCLI.path), "Debug voltguard binary not found")

        let help = try runProcess(builtCLI.path, arguments: ["update", "--help"])
        XCTAssertEqual(help.exitCode, 0, help.output)
        XCTAssertTrue(help.output.contains("--from-source"))

        let unknown = try runProcess(builtCLI.path, arguments: ["update", "--unknown-flag-test"])
        XCTAssertEqual(unknown.exitCode, 2, unknown.output)
    }

    private func extractJobBlock(_ jobName: String, in workflow: String) throws -> String {
        let lines = workflow.components(separatedBy: .newlines)
        guard let startIdx = lines.firstIndex(where: { $0 == "  \(jobName):" }) else {
            XCTFail("Job '\(jobName)' not found in release.yml")
            throw NSError(domain: "ReleaseAndPackagingTests", code: 1)
        }
        var endIdx = lines.count
        for idx in (startIdx + 1)..<lines.count {
            let line = lines[idx]
            if line.hasPrefix("  ") && !line.hasPrefix("    ") && line.hasSuffix(":") {
                endIdx = idx
                break
            }
        }
        return lines[startIdx..<endIdx].joined(separator: "\n")
    }
}
