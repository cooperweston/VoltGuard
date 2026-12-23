import CryptoKit
import Foundation
import XCTest
@testable import VoltGuardCore

final class UpdateCheckerAndPackageTests: XCTestCase {
    func testUpdateCheckerVersionComparison() {
        XCTAssertEqual(UpdateChecker.normalizeVersion("v1.2.3"), "1.2.3")
        XCTAssertEqual(UpdateChecker.normalizeVersion(" 1.2.3 "), "1.2.3")

        XCTAssertTrue(UpdateChecker.isVersion("1.2.1", newerThan: "1.2.0"))
        XCTAssertTrue(UpdateChecker.isVersion("v1.3.0", newerThan: "1.2.9"))
        XCTAssertTrue(UpdateChecker.isVersion("2.0.0", newerThan: "1.99.99"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0", newerThan: "1.2.0-rc1"))

        XCTAssertFalse(UpdateChecker.isVersion("1.2.0", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("v1.2.0", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.1.9", newerThan: "1.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.0-beta1", newerThan: "1.2.0"))

        XCTAssertEqual(UpdateChecker.SemanticVersion("1.2.3+build.5"), UpdateChecker.SemanticVersion("1.2.3"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.3+build.5", newerThan: "1.2.3"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.3", newerThan: "1.2.3+build.5"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.4+20261223", newerThan: "1.2.3+build.99"))

        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-rc.10", newerThan: "1.2.0-rc.2"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-beta", newerThan: "1.2.0-1"))
        XCTAssertTrue(UpdateChecker.isVersion("1.2.0-alpha.1", newerThan: "1.2.0-alpha"))

        XCTAssertNil(UpdateChecker.SemanticVersion("not-a-version"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.abc"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.3+"))
        XCTAssertNil(UpdateChecker.SemanticVersion("1.2.3-"))
        XCTAssertFalse(UpdateChecker.isVersion("not-a-version", newerThan: "0.0.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.2.abc", newerThan: "1.2.0"))
    }

    func testPackageChecksumStrictManifestValidation() throws {
        let data = Data("abc".utf8)
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let upperDigest = digest.uppercased()

        let validManifest = Data("\(digest)  VoltGuard-Intel.pkg\n".utf8)
        XCTAssertEqual(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: validManifest), digest)

        let upperManifest = Data("\(upperDigest)  VoltGuard-Intel.pkg\r\n".utf8)
        XCTAssertEqual(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: upperManifest), digest)

        XCTAssertThrowsError(try UpdatePackage.verify(Data("modified".utf8), named: "VoltGuard-Intel.pkg", manifest: validManifest)) { error in
            XCTAssertEqual(error as? PackageVerificationError, .corruptChecksum)
        }

        XCTAssertThrowsError(try UpdatePackage.verify(data, named: "VoltGuard-Apple-Silicon.pkg", manifest: validManifest)) { error in
            XCTAssertEqual(
                error as? PackageVerificationError,
                .invalidManifest("Missing entry for 'VoltGuard-Apple-Silicon.pkg'.")
            )
        }

        let dupManifest = Data("\(digest)  VoltGuard-Intel.pkg\n\(digest)  VoltGuard-Intel.pkg\n".utf8)
        XCTAssertThrowsError(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: dupManifest)) { error in
            XCTAssertEqual(
                error as? PackageVerificationError,
                .invalidManifest("Duplicate entries for 'VoltGuard-Intel.pkg' (2 found).")
            )
        }

        let conflictManifest = Data(("\(digest)  VoltGuard-Intel.pkg\n" + String(repeating: "0", count: 64) + "  VoltGuard-Intel.pkg\n").utf8)
        XCTAssertThrowsError(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: conflictManifest)) { error in
            guard case .some(PackageVerificationError.invalidManifest) = error as? PackageVerificationError else {
                return XCTFail("Expected invalidManifest, got \(error)")
            }
        }

        let singleSpaceManifest = Data("\(digest) VoltGuard-Intel.pkg\n".utf8)
        XCTAssertThrowsError(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: singleSpaceManifest))

        XCTAssertThrowsError(try UpdatePackage.verify(data, named: "../VoltGuard-Intel.pkg", manifest: validManifest))
    }

    func testDownloadRejectsInvalidURLsAndTagNames() async {
        let baseRelease = URL(string: "https://github.com/cooperweston/VoltGuard/releases/tag/v9.9.9")!
        let badCases: [ReleaseUpdateInfo] = [
            ReleaseUpdateInfo(
                currentVersion: "1.3.0",
                latestVersion: "9.9.9",
                tagName: "v9.9.9",
                releaseURL: baseRelease,
                tarballURL: nil,
                pkgURL: URL(string: "https://evil.example/VoltGuard-Intel.pkg")!,
                checksumsURL: URL(string: "https://github.com/cooperweston/VoltGuard/releases/download/v9.9.9/SHA256SUMS.txt")!,
                releaseNotes: nil,
                isUpdateAvailable: true
            ),
            ReleaseUpdateInfo(
                currentVersion: "1.3.0",
                latestVersion: "9.9.9",
                tagName: "../bad-tag",
                releaseURL: baseRelease,
                tarballURL: nil,
                pkgURL: URL(string: "https://github.com/cooperweston/VoltGuard/releases/download/v9.9.9/VoltGuard-Intel.pkg")!,
                checksumsURL: URL(string: "https://github.com/cooperweston/VoltGuard/releases/download/v9.9.9/SHA256SUMS.txt")!,
                releaseNotes: nil,
                isUpdateAvailable: true
            ),
            ReleaseUpdateInfo(
                currentVersion: "1.3.0",
                latestVersion: "1.3.0",
                tagName: "v1.3.0",
                releaseURL: baseRelease,
                tarballURL: nil,
                pkgURL: URL(string: "https://github.com/cooperweston/VoltGuard/releases/download/v1.3.0/VoltGuard-Intel.pkg")!,
                checksumsURL: URL(string: "https://github.com/cooperweston/VoltGuard/releases/download/v1.3.0/SHA256SUMS.txt")!,
                releaseNotes: nil,
                isUpdateAvailable: false
            ),
        ]

        for info in badCases {
            do {
                _ = try await UpdatePackage.download(info)
                XCTFail("Expected invalidResponse for tag \(info.tagName)")
            } catch UpdateCheckError.invalidResponse {
                // Expected
            } catch {
                XCTFail("Expected UpdateCheckError.invalidResponse, got \(error)")
            }
        }
    }

    func testParsePkgutilSignatureOutput() {
        let devIDOutput = """
        Package "VoltGuard-Intel.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Notarization: trusted by the Apple notary service
           Signed with a trusted timestamp on: 2026-12-23 05:00:00 +0000
           Certificate Chain:
            1. Developer ID Installer: Example Corp (AB12CD34EF)
            2. Developer ID Certification Authority
            3. Apple Root CA
        """
        XCTAssertEqual(
            UpdatePackage.parsePkgutilSignatureOutput(devIDOutput, exitCode: 0),
            .success(.signed(teamID: "AB12CD34EF", authority: "Developer ID Installer: Example Corp (AB12CD34EF)"))
        )

        let signedNoTeam = """
        Package "Local.pkg":
           Status: signed certificate
           Certificate Chain:
            1. Self-Signed Installer
        """
        XCTAssertEqual(
            UpdatePackage.parsePkgutilSignatureOutput(signedNoTeam, exitCode: 0),
            .success(.signed(teamID: nil, authority: "Self-Signed Installer"))
        )

        let unsignedOutput = """
        Package "VoltGuard-Intel.pkg":
           Status: no signature
        """
        XCTAssertEqual(
            UpdatePackage.parsePkgutilSignatureOutput(unsignedOutput, exitCode: 0),
            .success(.unsigned)
        )

        let invalidOutput = """
        Package "Tampered.pkg":
           Status: package is invalid (checksum did not verify)
        """
        guard case .failure(.signatureCheckFailed) = UpdatePackage.parsePkgutilSignatureOutput(invalidOutput, exitCode: 0) else {
            return XCTFail("Expected failure for invalid package")
        }

        let untrustedOutput = """
        Package "Untrusted.pkg":
           Status: signed by a certificate that is not trusted
        """
        guard case .failure(.signatureCheckFailed) = UpdatePackage.parsePkgutilSignatureOutput(untrustedOutput, exitCode: 0) else {
            return XCTFail("Expected failure for untrusted signature")
        }

        guard case .failure(.signatureCheckFailed) = UpdatePackage.parsePkgutilSignatureOutput("pkgutil failed", exitCode: 1) else {
            return XCTFail("Expected failure for non-zero exit code")
        }
    }

    func testDefaultSignaturePolicy() {
        XCTAssertEqual(UpdatePackage.defaultSignaturePolicy(pinnedTeamID: nil), .allowUnsignedIfUnpinned)
        XCTAssertEqual(UpdatePackage.defaultSignaturePolicy(pinnedTeamID: ""), .allowUnsignedIfUnpinned)
        XCTAssertEqual(UpdatePackage.defaultSignaturePolicy(pinnedTeamID: "AB12CD34EF"), .requireTeamID("AB12CD34EF"))
    }

    func testUpdateInstallCommandBuilderQuotingAndValidation() throws {
        XCTAssertEqual(UpdateInstallCommandBuilder.shellSingleQuote("/tmp/plain.pkg"), "'/tmp/plain.pkg'")
        XCTAssertEqual(UpdateInstallCommandBuilder.shellSingleQuote("/tmp/it's a $(test).pkg"), "'/tmp/it'\\''s a $(test).pkg'")

        let digest = String(repeating: "a", count: 64)
        let script = try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(
            sourcePackagePath: "/tmp/user's dir/VoltGuard.pkg",
            sha256Digest: digest,
            requiredTeamID: "AB12CD34EF"
        )
        XCTAssertTrue(script.contains("'/tmp/user'\\''s dir/VoltGuard.pkg'"))
        XCTAssertTrue(script.contains("/usr/bin/shasum -a 256 -c -"))
        XCTAssertTrue(script.contains("/usr/sbin/pkgutil --check-signature"))
        XCTAssertTrue(script.contains("'(AB12CD34EF)'"))
        XCTAssertTrue(script.contains("/usr/sbin/installer -pkg \"$dir/update.pkg\" -target /"))

        let unpinned = try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(
            sourcePackagePath: "/tmp/VoltGuard.pkg",
            sha256Digest: digest,
            requiredTeamID: nil
        )
        XCTAssertFalse(unpinned.contains("pkgutil --check-signature"))

        XCTAssertThrowsError(try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(sourcePackagePath: "", sha256Digest: digest))
        XCTAssertThrowsError(try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(sourcePackagePath: "/tmp/a\0b.pkg", sha256Digest: digest))
        XCTAssertThrowsError(try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(sourcePackagePath: "/tmp/a.pkg", sha256Digest: digest.uppercased()))
        XCTAssertThrowsError(try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(sourcePackagePath: "/tmp/a.pkg", sha256Digest: "short"))
        XCTAssertThrowsError(try UpdateInstallCommandBuilder.buildPrivilegedInstallScript(sourcePackagePath: "/tmp/a.pkg", sha256Digest: digest, requiredTeamID: "bad-team"))
    }
}
