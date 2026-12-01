import Foundation
import Testing
@testable import antimatter

struct UpdateCenterTests {

    @Test func normalizesVersionTags() {
        #expect(UpdateCenter.normalizedVersion(from: "v1.2.3") == "1.2.3")
        #expect(UpdateCenter.normalizedVersion(from: "V1.2.3") == "1.2.3")
        #expect(UpdateCenter.normalizedVersion(from: "1.2.3") == "1.2.3")
    }

    @Test func comparesSemanticVersions() {
        #expect(UpdateCenter.isVersion("1.2.4", newerThan: "1.2.3"))
        #expect(UpdateCenter.isVersion("1.3.0", newerThan: "1.2.9"))
        #expect(UpdateCenter.isVersion("2.0.0", newerThan: "1.9.9"))
        #expect(!UpdateCenter.isVersion("1.2.3", newerThan: "1.2.3"))
        #expect(!UpdateCenter.isVersion("1.2.3", newerThan: "1.2.4"))
        #expect(UpdateCenter.isVersion("1.5.8", newerThan: "1.5.7"))
    }

    @Test func parsesSHA256() {
        let data = Data("abc123def456  Antimatter-v1.0.0.zip\n".utf8)
        #expect(UpdateCenter.parseSHA256(data) == nil)
        let valid = String(repeating: "a", count: 64) + "  Antimatter-v1.0.0.zip\n"
        #expect(UpdateCenter.parseSHA256(Data(valid.utf8)) == String(repeating: "a", count: 64))
    }

    @Test func prefersAntimatterZipAsset() {
        let url = URL(string: "https://example.com/file")!
        let assets = [
            UpdateCenter.Release.Asset(name: "notes.txt", browserDownloadURL: url),
            UpdateCenter.Release.Asset(name: "OtherApp-1.0.0.zip", browserDownloadURL: url),
            UpdateCenter.Release.Asset(name: "Antimatter-1.5.8.zip", browserDownloadURL: url),
        ]
        #expect(UpdateCenter.preferredZipAsset(in: assets)?.name == "Antimatter-1.5.8.zip")
    }

    @Test func rejectsAmbiguousZipAssets() {
        let url = URL(string: "https://example.com/file")!
        let assets = [
            UpdateCenter.Release.Asset(name: "Foo-1.0.0.zip", browserDownloadURL: url),
            UpdateCenter.Release.Asset(name: "Bar-1.0.0.zip", browserDownloadURL: url),
        ]
        #expect(UpdateCenter.preferredZipAsset(in: assets) == nil)
    }
}
