import Foundation
import Testing
@testable import PulldownCore

/// FM10: opening a library must not rehash or read the files under Originals.
@Suite struct LibraryOpenCostTests {
    static let itemCount = 1_000

    /// A library with `itemCount` index rows, each backed by a small real file under Originals.
    private struct Fixture {
        let library: Library
        let files: [URL]
    }

    private static func makeFixture() throws -> Fixture {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulldown-opencost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let lib = try Library.create(inParent: parent)
        let now = Date()
        var files: [URL] = []
        files.reserveCapacity(itemCount)
        for i in 0..<itemCount {
            let month = String(format: "%02d", i % 12 + 1)
            let dir = "2024/2024-\(month)"
            let name = String(format: "IMG_%04d.JPG", i)
            let relativePath = "\(dir)/\(name)"
            let dirURL = lib.originalsURL.appendingPathComponent(dir, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let fileURL = lib.originalsURL.appendingPathComponent(relativePath)
            let bytes = Data("pulldown-\(i)".utf8)
            try bytes.write(to: fileURL)
            files.append(fileURL)
            try lib.index.insertItem(ItemRecord(
                id: nil, relativePath: relativePath, originalFilename: name,
                sizeBytes: Int64(bytes.count), sha256: String(repeating: "0", count: 64),
                mediaKind: .photo, uti: "public.jpeg", captureDate: now,
                width: nil, height: nil, durationSeconds: nil, cameraMake: nil, cameraModel: nil,
                latitude: nil, longitude: nil, livePairKey: nil, sourceDeviceID: nil,
                sourceDeviceName: nil, deviceFileKey: "key-\(i)", importSessionID: nil,
                importedAt: now, verifiedAt: now, deletedFromDeviceAt: nil))
        }
        return Fixture(library: lib, files: files)
    }

    private static func setPermissions(_ mode: Int, on files: [URL]) throws {
        for url in files {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
    }

    @Test func openDoesNotReadOriginals() throws {
        let fx = try Self.makeFixture()
        try Self.setPermissions(0o000, on: fx.files)
        defer { try? Self.setPermissions(0o644, on: fx.files) }

        // Sanity: the files really are unreadable, so any hashing open would fail.
        #expect(!FileManager.default.isReadableFile(atPath: fx.files[0].path))

        let reopened = try Library.open(at: fx.library.root)
        #expect(reopened.id == fx.library.id)
        #expect(try reopened.index.itemCount() == Self.itemCount)
    }

    @Test func openIsFast() throws {
        let fx = try Self.makeFixture()
        let clock = ContinuousClock()
        var timings: [Duration] = []
        for _ in 0..<5 {
            var opened: Library?
            let elapsed = try clock.measure {
                opened = try Library.open(at: fx.library.root)
            }
            #expect(try opened?.index.itemCount() == Self.itemCount)
            timings.append(elapsed)
        }
        let sorted = timings.sorted()
        let median = sorted[sorted.count / 2]
        print("LibraryOpenCostTests.openIsFast timings: \(timings) median: \(median)")
        #expect(median < .milliseconds(200))
    }
}
