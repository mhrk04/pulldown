import Foundation
import Testing
@testable import PulldownCore

/// A fresh, unique temp directory for download output.
private func makeDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-fake-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let created = Date(timeIntervalSince1970: 1_700_000_000)

private func item(
    _ name: String,
    bytes: Data = Data("hello world!".utf8),
    behavior: FakePhotoSource.FakeBehavior = .ok
) -> FakePhotoSource.FakeItem {
    FakePhotoSource.FakeItem(
        name: name, size: Int64(bytes.count), created: created, bytes: bytes, behavior: behavior
    )
}

@Suite struct FakePhotoSourceTests {
    @Test func catalogListsItemsWhileConnected() async throws {
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC"), item("IMG_2.MOV")])
        let catalog = try await source.catalog()
        #expect(catalog.map(\.fileName) == ["IMG_1.HEIC", "IMG_2.MOV"])
        #expect(catalog.map(\.handle) == ["IMG_1.HEIC", "IMG_2.MOV"])
        #expect(source.deviceID == "d1")
        #expect(source.deviceName == "iPhone")
    }

    @Test func catalogThrowsDisconnectedWhenNotConnected() async throws {
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC")])
        await source.setConnected(false)
        await #expect(throws: SourceError.disconnected) { try await source.catalog() }
    }

    @Test func okDownloadWritesBytes() async throws {
        let bytes = Data("original-heic-bytes".utf8)
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC", bytes: bytes)])
        let dir = try makeDir()
        let entry = try #require(try await source.catalog().first)
        let url = try await source.download(entry, into: dir)
        #expect(url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(url.lastPathComponent == "IMG_1.HEIC")
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func failThrowsNotOnDevice() async throws {
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC", behavior: .fail)])
        let dir = try makeDir()
        let entry = try #require(try await source.catalog().first)
        await #expect(throws: SourceError.notOnDevice) { try await source.download(entry, into: dir) }
    }

    @Test func zeroBytesWritesEmptyFile() async throws {
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC", behavior: .zeroBytes)])
        let dir = try makeDir()
        let entry = try #require(try await source.catalog().first)
        let url = try await source.download(entry, into: dir)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: url).isEmpty)
    }

    @Test func convertedWritesNewExtension() async throws {
        let jpg = Data("converted-jpeg".utf8)
        let source = FakePhotoSource(
            deviceID: "d1", name: "iPhone",
            items: [item("IMG_1.HEIC", behavior: .converted(ext: "JPG", bytes: jpg))]
        )
        let dir = try makeDir()
        let entry = try #require(try await source.catalog().first)
        let url = try await source.download(entry, into: dir)
        #expect(url.lastPathComponent == "IMG_1.JPG")
        #expect(try Data(contentsOf: url) == jpg)
    }

    @Test func disconnectMidWriteLeavesPartialAndThrows() async throws {
        let bytes = Data(repeating: 7, count: 100)
        let source = FakePhotoSource(
            deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC", bytes: bytes, behavior: .disconnectMidWrite)]
        )
        let dir = try makeDir()
        let entry = try #require(try await source.catalog().first)
        await #expect(throws: SourceError.disconnected) { try await source.download(entry, into: dir) }
        let partial = try Data(contentsOf: dir.appendingPathComponent("IMG_1.HEIC"))
        #expect(partial.count == 50)
        await #expect(throws: SourceError.disconnected) { try await source.catalog() }
    }

    @Test func disconnectAfterDownloads() async throws {
        let source = FakePhotoSource(
            deviceID: "d1", name: "iPhone", items: [item("IMG_1.HEIC"), item("IMG_2.HEIC"), item("IMG_3.HEIC")]
        )
        await source.set(disconnectAfterDownloads: 2)
        let dir = try makeDir()
        let catalog = try await source.catalog()
        _ = try await source.download(catalog[0], into: dir)
        _ = try await source.download(catalog[1], into: dir)
        await #expect(throws: SourceError.disconnected) { try await source.download(catalog[2], into: dir) }
    }

    @Test func deleteReportsPerHandle() async throws {
        let source = FakePhotoSource(deviceID: "d1", name: "iPhone", items: [item("h1"), item("h2")])
        await source.set(deleteFailures: ["h2"])
        let catalog = try await source.catalog()
        let outcomes = try await source.delete(catalog)
        #expect(outcomes["h1"] == .deleted)
        guard case .failed = outcomes["h2"] else {
            Issue.record("expected h2 to fail, got \(String(describing: outcomes["h2"]))")
            return
        }
        #expect(await source.deletedHandles == ["h1"])
        #expect(try await source.catalog().map(\.handle) == ["h2"])
    }

    @Test func deviceFileKeyFormat() {
        let entry = CatalogItem(
            handle: "x", fileName: "IMG_1.HEIC", catalogSize: 100,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000.7), uti: "public.heic", livePairKey: nil
        )
        #expect(deviceFileKey(deviceID: "d1", item: entry) == "d1|IMG_1.HEIC|100|1700000000")
    }
}
