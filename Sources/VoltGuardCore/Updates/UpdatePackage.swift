import CryptoKit
import Foundation
import Security

public enum PackageSignaturePolicy: Sendable, Equatable {
    case requireTeamID(String)
    case allowUnsignedIfUnpinned
}

public enum PackageSignatureStatus: Sendable, Equatable {
    case signed(teamID: String?, authority: String?)
    case unsigned
}

public enum PackageVerificationError: Error, LocalizedError, Equatable {
    case corruptChecksum
    case invalidManifest(String)
    case unsignedPackage
    case teamIDMismatch(expected: String, actual: String?)
    case signatureCheckFailed(String)
    case invalidInstallParameter(String)

    public var errorDescription: String? {
        switch self {
        case .corruptChecksum:
            return "Downloaded package SHA-256 checksum does not match SHA256SUMS.txt."
        case .invalidManifest(let detail):
            return "Invalid SHA256SUMS.txt manifest: \(detail)"
        case .unsignedPackage:
            return "Update package is unsigned, but this installation requires a signed package."
        case .teamIDMismatch(let expected, let actual):
            return "Update package Team ID (\(actual ?? "none")) does not match expected Team ID (\(expected))."
        case .signatureCheckFailed(let detail):
            return "Package signature verification failed: \(detail)"
        case .invalidInstallParameter(let detail):
            return "Invalid update installation parameter: \(detail)"
        }
    }
}

public enum UpdatePackage {
    public static func download(_ update: ReleaseUpdateInfo, allowReinstall: Bool = false) async throws -> (data: Data, digest: String) {
        guard (update.isUpdateAvailable || allowReinstall), let package = update.pkgURL, let manifest = update.checksumsURL,
              update.tagName.range(of: #"^v?[0-9][0-9A-Za-z.+-]*$"#, options: .regularExpression) != nil
        else { throw UpdateCheckError.invalidResponse }
        let base = "https://github.com/\(UpdateChecker.defaultRepo)/releases/download/\(update.tagName)/"
        guard package.absoluteString == base + package.lastPathComponent,
              package.pathExtension == "pkg", manifest.absoluteString == base + "SHA256SUMS.txt"
        else { throw UpdateCheckError.invalidResponse }

        let sums = try await fetch(manifest)
        let data = try await fetch(package)
        let digest = try verify(data, named: package.lastPathComponent, manifest: sums)
        return (data, digest)
    }

    public static func currentCodeURL() -> URL {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL
        }
        return Bundle.main.executableURL ?? Bundle.main.bundleURL
    }

    /// Reads the signing Team ID from a bundle or bare Mach-O executable (nil for unsigned or ad-hoc signed code).
    public static func teamID(at codeURL: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(codeURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as NSDictionary?,
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String else {
            return nil
        }
        let trimmed = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reads the signing Team ID from an app bundle or executable (nil for unsigned or ad-hoc signed code).
    public static func currentBundleTeamID(bundleURL: URL = currentCodeURL()) -> String? {
        teamID(at: bundleURL)
    }

    public static func currentInstallationTeamID(
        currentCodeURL: URL = currentCodeURL(),
        installedAppURL: URL = URL(fileURLWithPath: "/Applications/VoltGuard.app")
    ) -> String? {
        teamID(at: currentCodeURL) ?? teamID(at: installedAppURL)
    }

    public static func defaultSignaturePolicy(pinnedTeamID: String? = currentInstallationTeamID()) -> PackageSignaturePolicy {
        if let pinnedTeamID, !pinnedTeamID.isEmpty {
            return .requireTeamID(pinnedTeamID)
        }
        return .allowUnsignedIfUnpinned
    }

    /// Requires an exact single `<64-hex>  <filename>` entry for `name` (case-insensitive hex normalized to lowercase).
    public static func verify(_ data: Data, named name: String, manifest: Data) throws -> String {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\n"),
              !name.contains("\r") else {
            throw PackageVerificationError.invalidManifest("Invalid target filename '\(name)'.")
        }

        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let lines = String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline)
        var matchedDigests: [String] = []

        for rawLine in lines {
            let line = String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let sepRange = line.range(of: "  ") else {
                // Reject malformed lines that still appear to reference the target filename.
                if line.hasSuffix(name) {
                    throw PackageVerificationError.invalidManifest("Malformed entry for '\(name)'.")
                }
                continue
            }
            let hexPart = String(line[..<sepRange.lowerBound])
            let filePart = String(line[sepRange.upperBound...])
            guard filePart == name else { continue }
            guard hexPart.count == 64,
                  hexPart.utf8.allSatisfy({
                      ($0 >= 0x30 && $0 <= 0x39) ||
                      ($0 >= 0x41 && $0 <= 0x46) ||
                      ($0 >= 0x61 && $0 <= 0x66)
                  }) else {
                throw PackageVerificationError.invalidManifest("Invalid SHA-256 digest for '\(name)'.")
            }
            matchedDigests.append(hexPart.lowercased())
        }

        guard matchedDigests.count == 1 else {
            if matchedDigests.isEmpty {
                throw PackageVerificationError.invalidManifest("Missing entry for '\(name)'.")
            }
            throw PackageVerificationError.invalidManifest("Duplicate entries for '\(name)' (\(matchedDigests.count) found).")
        }

        guard matchedDigests[0] == digest else {
            throw PackageVerificationError.corruptChecksum
        }
        return digest
    }

    public static func parsePkgutilSignatureOutput(
        _ output: String,
        exitCode: Int32
    ) -> Result<PackageSignatureStatus, PackageVerificationError> {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.signatureCheckFailed("pkgutil exited with status \(exitCode)."))
        }

        let lower = trimmed.lowercased()
        if lower.contains("could not open package") || lower.contains("package does not exist") {
            return .failure(.signatureCheckFailed(trimmed))
        }

        var statusValue: String?
        let lines = trimmed.split(whereSeparator: \.isNewline)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("status:") {
                statusValue = String(line.dropFirst("status:".count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        guard let statusValue else {
            return .failure(.signatureCheckFailed(trimmed))
        }

        let statusLower = statusValue.lowercased()
        if statusLower.contains("invalid")
            || statusLower.contains("not trusted")
            || statusLower.contains("expired")
            || statusLower.contains("revoked") {
            return .failure(.signatureCheckFailed(trimmed))
        }

        // macOS `pkgutil --check-signature` exits 1 for valid unsigned packages (`Status: no signature`).
        if (statusLower == "no signature" || statusLower == "unsigned") && (exitCode == 0 || exitCode == 1) {
            return .success(.unsigned)
        }

        if statusLower.hasPrefix("signed") {
            guard exitCode == 0 else {
                return .failure(.signatureCheckFailed(trimmed))
            }
            var authority: String?
            var teamID: String?
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("1. ") {
                    let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty {
                        authority = value
                        if let matchRange = value.range(of: #"\(([A-Z0-9]{10})\)\s*$"#, options: .regularExpression) {
                            let token = value[matchRange].trimmingCharacters(in: .whitespaces)
                            teamID = String(token.dropFirst().dropLast())
                        }
                    }
                    break
                }
            }
            return .success(.signed(teamID: teamID, authority: authority))
        }

        return .failure(.signatureCheckFailed(trimmed))
    }

    public static func verifyPackageSignature(
        at url: URL,
        policy: PackageSignaturePolicy
    ) throws -> PackageSignatureStatus {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--check-signature", url.path]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let outputData = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()

        let output = String(decoding: outputData, as: UTF8.self)
        let status = try parsePkgutilSignatureOutput(output, exitCode: process.terminationStatus).get()

        switch policy {
        case .allowUnsignedIfUnpinned:
            return status
        case .requireTeamID(let expectedTeamID):
            switch status {
            case .unsigned:
                throw PackageVerificationError.unsignedPackage
            case .signed(let actualTeamID, _):
                guard actualTeamID == expectedTeamID else {
                    throw PackageVerificationError.teamIDMismatch(expected: expectedTeamID, actual: actualTeamID)
                }
                return status
            }
        }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

public enum UpdateInstallCommandBuilder {
    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func buildPrivilegedInstallScript(
        sourcePackagePath: String,
        sha256Digest: String,
        requiredTeamID: String? = nil
    ) throws -> String {
        guard !sourcePackagePath.isEmpty, !sourcePackagePath.contains("\0") else {
            throw PackageVerificationError.invalidInstallParameter("Source package path is empty or contains NUL.")
        }
        guard sha256Digest.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
            throw PackageVerificationError.invalidInstallParameter("SHA-256 digest must be 64 lowercase hex characters.")
        }
        if let requiredTeamID {
            guard requiredTeamID.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
                throw PackageVerificationError.invalidInstallParameter("Team ID must be 10 uppercase alphanumeric characters.")
            }
        }

        let quotedSource = shellSingleQuote(sourcePackagePath)
        let quotedDigest = shellSingleQuote(sha256Digest)

        var lines: [String] = [
            "set -eu",
            #"dir=$(/usr/bin/mktemp -d /private/var/tmp/voltguard.XXXXXXXX)"#,
            #"/bin/chmod 0700 "$dir""#,
            #"trap '/bin/rm -rf "$dir"' EXIT"#,
            #"/bin/cp -p -- "# + quotedSource + #" "$dir/update.pkg""#,
            #"printf '%s  %s\n' "# + quotedDigest + #" "$dir/update.pkg" | /usr/bin/shasum -a 256 -c -"#,
        ]

        if let requiredTeamID {
            let quotedTeamPattern = shellSingleQuote("(\(requiredTeamID))")
            lines.append(#"sig_out=$(/usr/sbin/pkgutil --check-signature "$dir/update.pkg")"#)
            lines.append(#"printf '%s\n' "$sig_out" | /usr/bin/grep -Eq '^[[:space:]]*Status:[[:space:]]*signed'"#)
            lines.append(#"! printf '%s\n' "$sig_out" | /usr/bin/grep -Eiq 'not trusted|invalid|expired|revoked'"#)
            lines.append(#"printf '%s\n' "$sig_out" | /usr/bin/grep -E '^[[:space:]]*1\.' | /usr/bin/grep -Fq -- "# + quotedTeamPattern)
        }

        lines.append(#"/usr/sbin/installer -pkg "$dir/update.pkg" -target /"#)
        return lines.joined(separator: "\n")
    }
}
