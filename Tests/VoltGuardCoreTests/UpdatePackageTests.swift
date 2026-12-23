import Foundation
import Testing
@testable import VoltGuardCore

@Test func packageChecksumRequiresMatchingContentsAndFilename() throws {
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let manifest = Data("\(digest)  VoltGuard-Intel.pkg\n".utf8)
    let data = Data("abc".utf8)
    #expect(try UpdatePackage.verify(data, named: "VoltGuard-Intel.pkg", manifest: manifest) == digest)
    #expect(throws: PackageVerificationError.corruptChecksum) {
        try UpdatePackage.verify(Data("modified".utf8), named: "VoltGuard-Intel.pkg", manifest: manifest)
    }
    #expect(throws: PackageVerificationError.invalidManifest("Missing entry for 'VoltGuard-Apple-Silicon.pkg'.")) {
        try UpdatePackage.verify(data, named: "VoltGuard-Apple-Silicon.pkg", manifest: manifest)
    }
}
