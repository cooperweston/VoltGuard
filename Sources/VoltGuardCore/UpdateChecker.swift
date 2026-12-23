import Foundation

public struct ReleaseUpdateInfo: Codable, Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let tagName: String
    public let releaseURL: URL
    public let tarballURL: URL?
    public let pkgURL: URL?
    public let checksumsURL: URL?
    public let releaseNotes: String?
    public let isUpdateAvailable: Bool

    public init(
        currentVersion: String,
        latestVersion: String,
        tagName: String,
        releaseURL: URL,
        tarballURL: URL?,
        pkgURL: URL?,
        checksumsURL: URL?,
        releaseNotes: String?,
        isUpdateAvailable: Bool
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.releaseURL = releaseURL
        self.tarballURL = tarballURL
        self.pkgURL = pkgURL
        self.checksumsURL = checksumsURL
        self.releaseNotes = releaseNotes
        self.isUpdateAvailable = isUpdateAvailable
    }

    /// Release page URL opened by the UI so users see verified install/update instructions
    /// instead of downloading an unsigned `.pkg` that Gatekeeper blocks under default settings.
    public var preferredDownloadURL: URL {
        releaseURL
    }
}

public enum UpdateCheckError: Error, LocalizedError, Sendable {
    case invalidURL
    case httpError(statusCode: Int)
    case noReleasePublished
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid GitHub Releases URL."
        case .httpError(let statusCode):
            return "GitHub Releases returned HTTP \(statusCode)."
        case .noReleasePublished:
            return "No GitHub Release has been published yet."
        case .invalidResponse:
            return "Could not parse GitHub Releases response."
        }
    }
}

public enum UpdateChecker {
    public static let defaultRepo = "cooperweston/VoltGuard"

    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: String
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }
    }

    /// Deterministic SemVer 2.0.0 representation.
    public struct SemanticVersion: Comparable, Sendable, Equatable {
        public enum PrereleaseIdentifier: Comparable, Sendable, Equatable {
            case numeric(Int)
            case alphanumeric(String)

            public static func < (lhs: PrereleaseIdentifier, rhs: PrereleaseIdentifier) -> Bool {
                switch (lhs, rhs) {
                case (.numeric(let a), .numeric(let b)):
                    return a < b
                case (.numeric, .alphanumeric):
                    // SemVer 2.0.0 §11.4.3: numeric identifiers always have lower precedence than non-numeric.
                    return true
                case (.alphanumeric, .numeric):
                    return false
                case (.alphanumeric(let a), .alphanumeric(let b)):
                    // SemVer 2.0.0 §11.4.2: ASCII sort order (deterministic across locales).
                    return a.utf8.lexicographicallyPrecedes(b.utf8)
                }
            }
        }

        public let major: Int
        public let minor: Int
        public let patch: Int
        public let prerelease: [PrereleaseIdentifier]

        public init?(_ raw: String) {
            let normalized = UpdateChecker.normalizeVersion(raw)
            guard !normalized.isEmpty else { return nil }

            // Separate and validate optional build metadata (+...), ignored for precedence per SemVer §10.
            let withoutBuild: Substring
            if let plusIdx = normalized.firstIndex(of: "+") {
                let buildPart = normalized[normalized.index(after: plusIdx)...]
                guard Self.isValidDotSeparatedIdentifiers(buildPart) else { return nil }
                withoutBuild = normalized[..<plusIdx]
            } else {
                withoutBuild = normalized[...]
            }

            // Split core and optional prerelease (-...).
            let corePart: Substring
            let prereleasePart: Substring?
            if let dashIdx = withoutBuild.firstIndex(of: "-") {
                corePart = withoutBuild[..<dashIdx]
                prereleasePart = withoutBuild[withoutBuild.index(after: dashIdx)...]
            } else {
                corePart = withoutBuild
                prereleasePart = nil
            }

            let coreComponents = corePart.split(separator: ".", omittingEmptySubsequences: false)
            guard coreComponents.count >= 2 && coreComponents.count <= 3 else { return nil }
            var nums: [Int] = []
            nums.reserveCapacity(3)
            for comp in coreComponents {
                guard !comp.isEmpty,
                      comp.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let val = Int(comp),
                      val >= 0 else {
                    return nil
                }
                nums.append(val)
            }
            self.major = nums[0]
            self.minor = nums[1]
            self.patch = nums.count == 3 ? nums[2] : 0

            if let prereleasePart {
                guard Self.isValidDotSeparatedIdentifiers(prereleasePart) else { return nil }
                let idents = prereleasePart.split(separator: ".", omittingEmptySubsequences: false)
                var parsed: [PrereleaseIdentifier] = []
                parsed.reserveCapacity(idents.count)
                for ident in idents {
                    if ident.allSatisfy({ $0.isASCII && $0.isNumber }), let num = Int(ident) {
                        parsed.append(.numeric(num))
                    } else {
                        parsed.append(.alphanumeric(String(ident)))
                    }
                }
                self.prerelease = parsed
            } else {
                self.prerelease = []
            }
        }

        private static func isValidDotSeparatedIdentifiers(_ s: Substring) -> Bool {
            guard !s.isEmpty else { return false }
            for ident in s.split(separator: ".", omittingEmptySubsequences: false) {
                guard !ident.isEmpty else { return false }
                for byte in ident.utf8 {
                    let isDigit = (byte >= 0x30 && byte <= 0x39)
                    let isUpper = (byte >= 0x41 && byte <= 0x5A)
                    let isLower = (byte >= 0x61 && byte <= 0x7A)
                    let isHyphen = (byte == 0x2D)
                    guard isDigit || isUpper || isLower || isHyphen else { return false }
                }
            }
            return true
        }

        public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

            // Same core: a prerelease has lower precedence than a normal version.
            if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
            if lhs.prerelease.isEmpty { return false }
            if rhs.prerelease.isEmpty { return true }

            let shared = min(lhs.prerelease.count, rhs.prerelease.count)
            for i in 0..<shared {
                if lhs.prerelease[i] != rhs.prerelease[i] {
                    return lhs.prerelease[i] < rhs.prerelease[i]
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    public static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    /// Compares semantic version strings deterministically per SemVer 2.0.0.
    /// Malformed version strings return `false`.
    public static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        guard let a = SemanticVersion(lhs), let b = SemanticVersion(rhs) else {
            return false
        }
        return a > b
    }

    public static func fetchLatestRelease(
        repo: String = defaultRepo,
        currentVersion: String = VoltGuardPaths.version,
        timeout: TimeInterval = 10
    ) async throws -> ReleaseUpdateInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw UpdateCheckError.invalidURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VoltGuard/\(normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidResponse
        }
        if http.statusCode == 404 {
            throw UpdateCheckError.noReleasePublished
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.httpError(statusCode: http.statusCode)
        }

        let decoded: GitHubReleaseResponse
        do {
            decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        } catch {
            throw UpdateCheckError.invalidResponse
        }

        guard let releaseURL = URL(string: decoded.htmlURL),
              SemanticVersion(decoded.tagName) != nil else {
            throw UpdateCheckError.invalidResponse
        }

        let latestVersion = normalizeVersion(decoded.tagName)
        let normalizedCurrent = normalizeVersion(currentVersion)

        let currentArch: String = {
            #if arch(arm64)
            return "arm64"
            #else
            return "x86_64"
            #endif
        }()
        let tarballURL = (
            decoded.assets.first(where: { $0.name.hasSuffix("-universal.tar.gz") })
                ?? decoded.assets.first(where: { $0.name.hasSuffix("-\(currentArch).tar.gz") })
        ).flatMap { URL(string: $0.browserDownloadURL) }
        let installer = currentArch == "arm64" ? "VoltGuard-Apple-Silicon.pkg" : "VoltGuard-Intel.pkg"
        let pkgURL = (
            decoded.assets.first(where: { $0.name == installer }) ??
            decoded.assets.first(where: { $0.name.hasSuffix("-universal.pkg") })
                ?? decoded.assets.first(where: { $0.name.hasSuffix("-\(currentArch).pkg") })
        ).flatMap { URL(string: $0.browserDownloadURL) }
        let checksumsURL = decoded.assets
            .first(where: { $0.name == "SHA256SUMS.txt" })
            .flatMap { URL(string: $0.browserDownloadURL) }

        return ReleaseUpdateInfo(
            currentVersion: normalizedCurrent,
            latestVersion: latestVersion,
            tagName: decoded.tagName,
            releaseURL: releaseURL,
            tarballURL: tarballURL,
            pkgURL: pkgURL,
            checksumsURL: checksumsURL,
            releaseNotes: decoded.body,
            isUpdateAvailable: isVersion(latestVersion, newerThan: normalizedCurrent)
        )
    }
}
