import Foundation
import Testing
@testable import PulldownCore

/// A URL for `manifest.jsonl` inside a fresh, unique temp directory.
private func makeManifestURL() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-manifest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("manifest.jsonl")
}

private func manifestSession() -> ManifestEntry {
    .session(SessionRecord(
        id: "s1", deviceID: "d1",
        startedAt: Date(timeIntervalSince1970: 1_700_000_000),
        finishedAt: Date(timeIntervalSince1970: 1_700_000_600),
        status: .completed, copied: 2, deduplicated: 1, skippedExisting: 0,
        skippedICloud: 3, failed: 0, bytes: 12_345, convertedByDevice: false
    ))
}

private func manifestImported(name: String = "IMG_1.HEIC") -> ManifestEntry {
    .imported(ItemRecord(
        id: nil,
        relativePath: "Originals/2023/2023-11/\(name)",
        originalFilename: name,
        sizeBytes: 100,
        sha256: String(repeating: "a", count: 64),
        mediaKind: .photo,
        uti: "public.heic",
        captureDate: Date(timeIntervalSince1970: 1_700_000_000),
        width: 4032,
        height: 3024,
        durationSeconds: nil,
        cameraMake: "Apple",
        cameraModel: "iPhone 15",
        latitude: 37.3349,
        longitude: -122.009,
        livePairKey: nil,
        sourceDeviceID: "d1",
        sourceDeviceName: "iPhone d1",
        deviceFileKey: "d1|\(name)|100|1700000000",
        importSessionID: "s1",
        importedAt: Date(timeIntervalSince1970: 1_700_000_100),
        verifiedAt: Date(timeIntervalSince1970: 1_700_000_101),
        deletedFromDeviceAt: nil
    ))
}

private func manifestDeleted() -> ManifestEntry {
    .deleted(deviceFileKey: "d1|IMG_1.HEIC|100|1700000000",
             sha256: String(repeating: "a", count: 64),
             at: Date(timeIntervalSince1970: 1_700_000_200))
}

@Suite struct ManifestTests {
    @Test func appendReadRoundTrip() throws {
        let url = try makeManifestURL()
        let manifest = try Manifest(url: url)
        let entries = [manifestSession(), manifestImported(), manifestDeleted()]
        for e in entries { try manifest.append(e) }
        let result = try Manifest.read(url: url)
        #expect(result.entries == entries)
        #expect(result.skippedLines == 0)
    }

    @Test func appendIsDurable() throws {
        let url = try makeManifestURL()
        let a = try Manifest(url: url)
        try a.append(manifestSession())
        try a.append(manifestImported())
        let b = try Manifest(url: url)
        try b.append(manifestDeleted())
        let result = try Manifest.read(url: url)
        #expect(result.entries == [manifestSession(), manifestImported(), manifestDeleted()])
        #expect(result.skippedLines == 0)
    }

    @Test func oneJSONObjectPerLine() throws {
        let url = try makeManifestURL()
        let manifest = try Manifest(url: url)
        try manifest.append(manifestImported())
        try manifest.append(manifestDeleted())
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasSuffix("\n"))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        #expect(lines.count == 2)
        let types = try lines.map { line -> String? in
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8))
            return (obj as? [String: Any])?["type"] as? String
        }
        #expect(types == ["imported", "deleted"])
    }

    @Test func readSkipsTruncatedLastLine() throws {
        let url = try makeManifestURL()
        let manifest = try Manifest(url: url)
        try manifest.append(manifestSession())
        try manifest.append(manifestImported())
        try manifest.append(manifestDeleted())
        let data = try Data(contentsOf: url)
        try data.prefix(data.count - 10).write(to: url)
        let result = try Manifest.read(url: url)
        #expect(result.entries == [manifestSession(), manifestImported()])
        #expect(result.skippedLines == 1)
    }

    @Test func readSkipsGarbageMiddleLine() throws {
        let url = try makeManifestURL()
        let manifest = try Manifest(url: url)
        try manifest.append(manifestSession())
        try manifest.append(manifestImported())
        let text = try String(contentsOf: url, encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        let corrupted = lines[0] + "\nnot json\n" + lines[1] + "\n"
        try Data(corrupted.utf8).write(to: url)
        let result = try Manifest.read(url: url)
        #expect(result.entries == [manifestSession(), manifestImported()])
        #expect(result.skippedLines == 1)
    }

    @Test func appendAfterTruncatedLineStartsNewLine() throws {
        let url = try makeManifestURL()
        let manifest = try Manifest(url: url)
        try manifest.append(manifestSession())
        try manifest.append(manifestImported())
        try manifest.append(manifestDeleted())
        let data = try Data(contentsOf: url)
        try data.prefix(data.count - 10).write(to: url)
        try Manifest(url: url).append(manifestImported(name: "IMG_2.HEIC"))
        let result = try Manifest.read(url: url)
        #expect(result.entries == [manifestSession(), manifestImported(), manifestImported(name: "IMG_2.HEIC")])
        #expect(result.skippedLines == 1)
    }

    @Test func readMissingFileIsEmpty() throws {
        let url = try makeManifestURL()
        let result = try Manifest.read(url: url)
        #expect(result.entries.isEmpty)
        #expect(result.skippedLines == 0)
    }
}
