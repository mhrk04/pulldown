import Foundation
import Testing
@testable import PulldownCore

private typealias FakeItem = FakePhotoSource.FakeItem

private let devA = "dev-A"
private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

/// A JPEG FakeItem whose catalog size equals its byte count.
private func fake(_ name: String, _ created: Date, _ bytes: Data) -> FakeItem {
    FakeItem(name: name, size: Int64(bytes.count), created: created, bytes: bytes, uti: "public.jpeg")
}

/// `n` distinct JPEG photos IMG_1…IMG_n, oldest first, handle == file name.
private func photos(_ n: Int) throws -> [FakeItem] {
    try (1...n).map { fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0)) }
}

private func source(_ items: [FakeItem]) -> FakePhotoSource {
    FakePhotoSource(deviceID: devA, name: "iPhone A", items: items)
}

@discardableResult
private func importAll(_ lib: Library, _ src: FakePhotoSource) async throws -> ImportSessionResult {
    let plan = try await planAll(src, library: lib)
    return await ImportExecutor(library: lib, source: src, inspector: StubInspector()).run(plan)
}

private func rebuild(_ lib: Library) async throws -> RebuildReport {
    try await IndexRebuilder().rebuild(lib, inspector: StubInspector())
}

/// The fields a rebuild must bring back exactly.
private struct RowSnapshot: Hashable {
    let deviceFileKey: String?
    let sha256: String
    let relativePath: String
    let importSessionID: String?
    let sourceDeviceID: String?
    let sourceDeviceName: String?
    let deletedFromDeviceAt: Date?

    init(_ r: ItemRecord) {
        deviceFileKey = r.deviceFileKey
        sha256 = r.sha256
        relativePath = r.relativePath
        importSessionID = r.importSessionID
        sourceDeviceID = r.sourceDeviceID
        sourceDeviceName = r.sourceDeviceName
        deletedFromDeviceAt = r.deletedFromDeviceAt
    }
}

private func snapshot(_ lib: Library, _ catalog: [CatalogItem]) throws -> Set<RowSnapshot> {
    Set(try indexRows(lib, deviceID: devA, catalog).map(RowSnapshot.init))
}

/// Wipes the index and checks it is empty.
private func wipe(_ lib: Library) throws {
    try lib.index.resetAll()
    #expect(try lib.index.itemCount() == 0)
}

/// Five photos imported, then IMG_1 freed from the device at `fixedNow` (IMG_2…5 fail deletion).
private func importedAndFreed() async throws -> (Library, FakePhotoSource, [CatalogItem]) {
    let lib = try makeLibrary()
    let src = source(try photos(5))
    let catalog = try await src.catalog()
    let r = try await importAll(lib, src)
    #expect(r.copied == 5)

    let set = try DeletionPlanner().eligible(catalog: catalog, deviceID: devA, index: lib.index)
    #expect(set.items.count == 5)
    await src.set(deleteFailures: ["IMG_2.JPG", "IMG_3.JPG", "IMG_4.JPG", "IMG_5.JPG"])
    let confirmed = DeletionConfirmation(count: set.items.count, bytes: set.totalBytes).confirm(set)
    let result = await DeletionExecutor().run(confirmed, source: src, library: lib, now: { fixedNow })
    #expect(result.deleted.map(\.catalogItem.handle) == ["IMG_1.JPG"])
    return (lib, src, catalog)
}

/// Removes the second half of the manifest's last line (and its newline).
private func truncateLastManifestLine(_ lib: Library) throws {
    var data = try Data(contentsOf: lib.manifestURL)
    while data.last == UInt8(ascii: "\n") { data.removeLast() }
    let lastStart = (data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 }) ?? data.startIndex
    let half = (data.endIndex - lastStart) / 2
    try data.prefix(lastStart + half).write(to: lib.manifestURL)
}

@Suite struct IndexRebuilderTests {
    // TC-001-30
    @Test func rebuildRestoresEverything() async throws {
        let (lib, _, catalog) = try await importedAndFreed()
        let rowsBefore = try snapshot(lib, catalog)
        let sessionsBefore = try lib.index.sessions()
        let devicesBefore = try lib.index.devices()
        #expect(rowsBefore.count == 5)

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report == RebuildReport(
            restoredFromManifest: 5, addedFromDisk: 0, skippedManifestLines: 0, missingFiles: 0,
            invalidEntries: 0))

        #expect(try lib.index.itemCount() == 5)
        #expect(try snapshot(lib, catalog) == rowsBefore)
        let rows = try indexRows(lib, deviceID: devA, catalog)
        #expect(rows.first { $0.originalFilename == "IMG_1.JPG" }?.deletedFromDeviceAt == fixedNow)
        #expect(rows.filter { $0.originalFilename != "IMG_1.JPG" }.allSatisfy { $0.deletedFromDeviceAt == nil })

        let sessionsAfter = try lib.index.sessions()
        #expect(sessionsAfter.count == sessionsBefore.count)
        #expect(sessionsAfter.map(\.id) == sessionsBefore.map(\.id))
        let devicesAfter = try lib.index.devices()
        #expect(devicesAfter.map(\.id) == devicesBefore.map(\.id))
        #expect(devicesAfter.map(\.name) == devicesBefore.map(\.name))
    }

    // TC-001-30 step 5
    @Test func reimportAfterRebuildCopiesNothing() async throws {
        let (lib, src, _) = try await importedAndFreed()
        try wipe(lib)
        _ = try await rebuild(lib)

        let plan = try await planAll(src, library: lib)
        #expect(plan.newItems.isEmpty)
        #expect(plan.selected.isEmpty)
    }

    @Test func handAddedFileIndexedWithoutDeviceKey() async throws {
        let lib = try makeLibrary()
        try await importAll(lib, source(try photos(2)))

        let folder = lib.originalsURL.appendingPathComponent("2023/2023-07", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hand = folder.appendingPathComponent("HAND.JPG")
        try jpegData(date: "2023:07:14 09:00:00", seed: 99).write(to: hand)
        let handSHA = try sha256(of: hand)

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.restoredFromManifest == 2)
        #expect(report.addedFromDisk == 1)
        #expect(try lib.index.itemCount() == 3)

        let row = try #require(try lib.index.firstItem(sha256: handSHA))
        #expect(row.deviceFileKey == nil)
        #expect(row.sha256 == handSHA)
        #expect(row.relativePath == "Originals/2023/2023-07/HAND.JPG")
    }

    @Test func missingFileCounted() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(3))
        let catalog = try await src.catalog()
        try await importAll(lib, src)
        let gone = try #require(try indexRows(lib, deviceID: devA, catalog)
            .first { $0.originalFilename == "IMG_2.JPG" })
        try FileManager.default.removeItem(at: lib.root.appendingPathComponent(gone.relativePath))

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.missingFiles == 1)
        #expect(report.restoredFromManifest == 2)
        #expect(report.addedFromDisk == 0)
        #expect(try lib.index.itemCount() == 2)
        let rows = try indexRows(lib, deviceID: devA, catalog)
        #expect(!rows.contains { $0.relativePath == gone.relativePath })
        #expect(try lib.index.firstItem(sha256: gone.sha256) == nil)
    }

    // EC-001-11
    @Test func rebuildSkipsCorruptLine() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(3))
        let catalog = try await src.catalog()
        try await importAll(lib, src)
        let rowsBefore = try snapshot(lib, catalog)
        let linesBefore = try manifestEntries(lib).count
        try truncateLastManifestLine(lib)
        #expect(try Manifest.read(url: lib.manifestURL).skippedLines == 1)
        #expect(try manifestEntries(lib).count == linesBefore - 1)

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.skippedManifestLines == 1)
        #expect(report.restoredFromManifest == 3)
        #expect(report.missingFiles == 0)
        #expect(report.addedFromDisk == 0)
        #expect(try snapshot(lib, catalog) == rowsBefore)
        #expect(try lib.index.sessions().count == 1)
    }

    @Test func rebuildIsIdempotent() async throws {
        let (lib, _, catalog) = try await importedAndFreed()
        try wipe(lib)
        let first = try await rebuild(lib)
        let countAfterFirst = try lib.index.itemCount()
        let rowsAfterFirst = try snapshot(lib, catalog)

        let second = try await rebuild(lib)
        #expect(second.restoredFromManifest == first.restoredFromManifest)
        #expect(second == first)
        #expect(try lib.index.itemCount() == countAfterFirst)
        #expect(countAfterFirst == 5)
        #expect(try snapshot(lib, catalog) == rowsAfterFirst)
        #expect(try lib.index.sessions().count == 1)
        #expect(try lib.index.devices().count == 1)
    }

    @Test func dedupRowsRestored() async throws {
        let lib = try makeLibrary()
        let bytes = try jpegData(seed: 7)
        let src = source([
            fake("IMG_A.JPG", localDate(2024, 3, 1), bytes),
            fake("IMG_B.JPG", localDate(2024, 3, 2), bytes),
        ])
        let catalog = try await src.catalog()
        try await importAll(lib, src)
        #expect(try indexRows(lib, deviceID: devA, catalog).count == 2)

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.restoredFromManifest == 2)
        #expect(report.addedFromDisk == 0)
        #expect(report.missingFiles == 0)
        let rows = try indexRows(lib, deviceID: devA, catalog)
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.relativePath)).count == 1)
        #expect(try lib.index.itemCount() == 2)
    }

    @Test func ignoresHiddenAndTempFiles() async throws {
        let lib = try makeLibrary()
        try await importAll(lib, source(try photos(1)))
        let folder = lib.originalsURL.appendingPathComponent("2024", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try jpegData(seed: 42).write(to: folder.appendingPathComponent(".DS_Store"))

        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.addedFromDisk == 0)
        #expect(report.restoredFromManifest == 1)
        #expect(try lib.index.itemCount() == 1)
    }

    // Task 8.3 (SEC-3): crafted manifest paths/hashes are never restored.
    @Test func rebuildSkipsInvalidManifestEntries() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(1))
        let catalog = try await src.catalog()
        try await importAll(lib, src)
        let real = try #require(try indexRows(lib, deviceID: devA, catalog).first)
        // A file that exists at root/escaped.jpg, reachable only through "..".
        try Data(contentsOf: lib.root.appendingPathComponent(real.relativePath))
            .write(to: lib.root.appendingPathComponent("escaped.jpg"))
        var traversal = real
        traversal.relativePath = "Originals/../escaped.jpg"
        traversal.deviceFileKey = nil
        var badHash = real
        badHash.sha256 = "../../" + String(repeating: "a", count: 58)
        badHash.deviceFileKey = nil
        try lib.manifest.append(.imported(traversal))
        try lib.manifest.append(.imported(badHash))
        try wipe(lib)
        let report = try await rebuild(lib)
        #expect(report.restoredFromManifest == 1)
        #expect(report.invalidEntries == 2)
        #expect(try lib.index.itemCount() == 1)
        #expect(try indexRows(lib, deviceID: devA, catalog).map(\.relativePath) == [real.relativePath])
    }

    // Task 8.3: a failure during the disk walk leaves the previous index intact.
    @Test func failedRebuildKeepsPreviousIndex() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(2))
        try await importAll(lib, src)
        // A row only the index knows about: a reset would lose it.
        var extra = try #require(try indexRows(lib, deviceID: devA, try await src.catalog()).first)
        extra.id = nil
        extra.relativePath = "Originals/extra.jpg"
        extra.deviceFileKey = nil
        try lib.index.insertItem(extra)
        #expect(try lib.index.itemCount() == 3)
        // An unreadable hand-added file makes hashing throw during the walk.
        let folder = lib.originalsURL.appendingPathComponent("2023", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let locked = folder.appendingPathComponent("LOCKED.JPG")
        try jpegData(seed: 77).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        await #expect(throws: (any Error).self) {
            _ = try await IndexRebuilder().rebuild(lib, inspector: NonReadingInspector())
        }
        #expect(try lib.index.itemCount() == 3)
    }
}

/// Reports every file as a photo without reading it.
private struct NonReadingInspector: MediaInspecting {
    func inspect(_ url: URL) async throws -> MediaInfo {
        MediaInfo(kind: .photo, captureDate: nil, width: 1, height: 1)
    }
}
