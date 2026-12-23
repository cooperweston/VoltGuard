import CryptoKit
import Foundation

public enum UpdatePackage {
    public static func download(_ update: ReleaseUpdateInfo) async throws -> (data: Data, digest: String) {
        guard update.isUpdateAvailable, let package = update.pkgURL, let manifest = update.checksumsURL,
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

    static func verify(_ data: Data, named name: String, manifest: Data) throws -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let lines = String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.contains(where: { $0 == "\(digest)  \(name)" }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return digest
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
