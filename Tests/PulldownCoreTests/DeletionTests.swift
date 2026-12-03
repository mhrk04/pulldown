import Foundation
import Testing
@testable import PulldownCore

// Compile-time guard (EC-001-2): `ConfirmedDeletion(set:)` must NOT be constructible outside
// Deletion.swift. Its init is `fileprivate`, so the only way to obtain one is
// `DeletionConfirmation.confirm(_:)`. No test here calls the init directly, because such a
// test would (correctly) fail to compile.

private typealias FakeItem = FakePhotoSource.FakeItem

private let devA = "dev-A"
private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

/// A FakeItem whose catalog size equals its byte count.
private func fake(
    _ name: String, _ created: Date, _ bytes: Data, behavior: FakePhotoSource.FakeBehavior = .ok,
    pair: String? = nil, handle: String? = nil
) -> FakeItem {
    FakeItem(
        name: name, size: Int64(bytes.count), created: created, bytes: bytes,
        behavior: behavior, livePairKey: pair, handle: handle,
        uti: name.uppercased().hasSuffix(".MOV") ? "com.apple.quicktime-movie" : "public.jpeg")
}

private typealias FakeSidecar = FakePhotoSource.FakeSidecar

/// A Live Photo still `<base>.HEIC` (handle == file name) with a `<base>.MOV` sidecar and, if
/// `aae` is given, a `<base>.AAE` edit sidecar.
private func livePhoto(_ base: String, _ created: Date, seed: Int, aae: Data? = nil) throws -> FakeItem {
    var sidecars = [FakeSidecar(name: "\(base).MOV", kind: .liveVideo, bytes: Data("MOV bytes \(seed)".utf8))]
    if let aae { sidecars.append(FakeSidecar(name: "\(base).AAE", kind: .adjustment, bytes: aae)) }
    let still = try jpegData(seed: seed)
    return FakeItem(
        name: "\(base).HEIC", size: Int64(still.count), created: created, bytes: still,
        uti: "public.heic", sidecars: sidecars)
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

@discardableResult
private func importOldest(_ n: Int, _ lib: Library, _ src: FakePhotoSource) async throws -> ImportSessionResult {
    let plan = try await planOldest(n, src, library: lib)
    return await ImportExecutor(library: lib, source: src, inspector: StubInspector()).run(plan)
}

private func eligible(_ lib: Library, _ src: FakePhotoSource) async throws -> EligibleSet {
    try DeletionPlanner().eligible(catalog: try await src.catalog(), deviceID: src.deviceID, index: lib.index)
}

private func confirm(_ set: EligibleSet) -> ConfirmedDeletion {
    DeletionConfirmation(count: set.items.count, bytes: set.totalBytes).confirm(set)
}

private func runDelete(_ set: EligibleSet, _ lib: Library, _ src: FakePhotoSource) async -> DeletionResult {
    await DeletionExecutor().run(confirm(set), source: src, library: lib, now: { fixedNow })
}

private func handles(_ items: [EligibleItem]) -> [String] { items.map(\.catalogItem.handle).sorted() }

/// Library file URL for the row imported from the catalog item with `handle`.
private func libraryFile(_ set: EligibleSet, _ lib: Library, handle: String) throws -> URL {
    let item = try #require(set.items.first { $0.catalogItem.handle == handle })
    return lib.root.appendingPathComponent(item.record.relativePath)
}

/// Flips one byte in the middle of the file, keeping its size.
private func corrupt(_ url: URL) throws {
    var data = try Data(contentsOf: url)
    let i = data.count / 2
    data[i] ^= 0xFF
    try data.write(to: url)
}

private func deletedEntries(_ lib: Library) throws -> [(key: String, sha: String, at: Date)] {
    try manifestEntries(lib).compactMap {
        if case let .deleted(key, sha, at) = $0 { return (key, sha, at) } else { return nil }
    }
}

@Suite struct DeletionTests {
    // TC-001-19
    @Test func eligibleOnlyImported() async throws {
        let lib = try makeLibrary()
        let items = try photos(5)
        let src = source(items)
        let r = try await importOldest(3, lib, src)
        #expect(r.copied == 3)

        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_1.JPG", "IMG_2.JPG", "IMG_3.JPG"])
        #expect(set.totalBytes == items.prefix(3).reduce(Int64(0)) { $0 + $1.catalog.catalogSize })
    }

    // TC-001-20
    @Test func confirmationCopy() {
        let size = ByteCountFormatter.string(fromByteCount: 3_200_000_000, countStyle: .file)
        #expect(size.contains("3.2"))
        let c = DeletionConfirmation(count: 3, bytes: 3_200_000_000)
        #expect(c.title == "Free Up Space")
        #expect(c.message == "Delete 3 items (\(size)) from this iPhone? If iCloud Photos is on, they will also be deleted from iCloud and your other devices. They stay in Recently Deleted on the iPhone for 30 days before the space is freed.")
    }

    // TC-001-21, EC-001-1
    @Test func reverifyBeforeDelete() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(3))
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 3)

        let f2 = try libraryFile(set, lib, handle: "IMG_2.JPG")
        let sizeBefore = try Data(contentsOf: f2).count
        try corrupt(f2)
        #expect(try Data(contentsOf: f2).count == sizeBefore)
        try FileManager.default.removeItem(at: try libraryFile(set, lib, handle: "IMG_3.JPG"))

        let result = await runDelete(set, lib, src)
        #expect(await src.deletedHandles == ["IMG_1.JPG"])
        #expect(result.deleted.count == 1)
        #expect(handles(result.mismatched) == ["IMG_2.JPG"])
        #expect(handles(result.missing) == ["IMG_3.JPG"])
    }

    // Task 8.3 (SEC-3): a row whose path escapes the library is never trusted, even if the
    // file it points to has the right hash.
    @Test func invalidStoredPathIsMismatched() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(1))
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        let item = try #require(set.items.first)
        let outside = lib.root.deletingLastPathComponent()
            .appendingPathComponent("pulldown-escaped-\(UUID().uuidString).jpg")
        try Data(contentsOf: try libraryFile(set, lib, handle: "IMG_1.JPG")).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        var record = item.record
        record.relativePath = "../" + outside.lastPathComponent
        let crafted = EligibleSet(items: [EligibleItem(catalogItem: item.catalogItem, record: record)])
        let result = await runDelete(crafted, lib, src)
        #expect(await src.deletedHandles.isEmpty)
        #expect(result.deleted.isEmpty)
        #expect(handles(result.mismatched) == ["IMG_1.JPG"])
    }

    // TC-001-22 (M9.1: migrated to a still with a MOV sidecar). A changed video file keeps
    // the still on the phone, because deleting the still deletes its video too.
    @Test func livePairAtomic() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let src = source([
            try livePhoto("IMG_5", created, seed: 5),
            fake("IMG_6.JPG", localDate(2024, 3, 6), try jpegData(seed: 6)),
        ])
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 2)

        let still = try #require(set.items.first { $0.catalogItem.handle == "IMG_5.HEIC" })
        let movURL = lib.root.appendingPathComponent(still.record.relativePath)
            .deletingPathExtension().appendingPathExtension("MOV")
        try corrupt(movURL)
        let result = await runDelete(set, lib, src)

        #expect(await src.deletedHandles == ["IMG_6.JPG"])
        #expect(handles(result.deleted) == ["IMG_6.JPG"])
        #expect(handles(result.mismatched) == ["IMG_5.HEIC"])
    }

    // M9.1: an item with sidecars is eligible only when every part has a row, and deleting it
    // deletes the still once and records every part.
    @Test func deletionRequiresAllParts() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let live = try livePhoto("IMG_5", created, seed: 5, aae: Data("<plist>edit</plist>".utf8))
        let plain = fake("IMG_6.JPG", localDate(2024, 3, 6), try jpegData(seed: 6))
        let src = source([live, plain])
        try await importAll(lib, src)

        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_5.HEIC", "IMG_6.JPG"])
        #expect(set.totalBytes == live.catalog.totalSize + plain.catalog.catalogSize)
        #expect(live.catalog.totalSize > live.catalog.catalogSize)

        // Without its video row, the still is not eligible.
        let key = deviceFileKey(deviceID: devA, item: live.catalog)
        let videoRow = try #require(try lib.index.items(deviceFileKeys: [key + "|sidecar:liveVideo"]).first)
        try lib.index.db.execute("DELETE FROM items WHERE id = ?", [.int(try #require(videoRow.id))])
        #expect(handles(try await eligible(lib, src).items) == ["IMG_6.JPG"])
        // A stale set that still lists it deletes nothing for it.
        let stale = await runDelete(set, lib, src)
        #expect(await src.deletedHandles == ["IMG_6.JPG"])
        #expect(stale.failed.map(\.0.catalogItem.handle) == ["IMG_5.HEIC"])
        try lib.index.insertItem(videoRow)

        let ready = try await eligible(lib, src)
        #expect(handles(ready.items) == ["IMG_5.HEIC"])
        let result = await runDelete(ready, lib, src)
        #expect(handles(result.deleted) == ["IMG_5.HEIC"])
        #expect(await src.deletedHandles == ["IMG_6.JPG", "IMG_5.HEIC"])
        let keys = [key, key + "|sidecar:liveVideo", key + "|sidecar:adjustment"]
        let rows = try lib.index.items(deviceFileKeys: Set(keys))
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.deletedFromDeviceAt == fixedNow })
        #expect(Set(try deletedEntries(lib).map(\.key)).isSuperset(of: keys))
    }

    // M9.1: an edit file that changed on the phone since the import blocks the delete.
    @Test func editedSidecarBlocksDelete() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let live = try livePhoto("IMG_5", created, seed: 5, aae: Data("<plist>edit</plist>".utf8))
        let src = source([live])
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 1)

        // Same still and video; the edit file was re-saved with other bytes.
        await src.setItems([try livePhoto("IMG_5", created, seed: 5, aae: Data("<plist>edited again</plist>".utf8))])
        #expect(try await eligible(lib, src).items.isEmpty)
        let result = await runDelete(set, lib, src)
        #expect(await src.deletedHandles.isEmpty)
        #expect(result.deleted.isEmpty)
    }

    @Test func pairNotEligibleUnlessBothImported() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let src = source([
            fake("IMG_5.HEIC", created, try jpegData(seed: 5), pair: "p5"),
            fake("IMG_5.MOV", created, Data("MOV fake movie bytes for pair p5".utf8), behavior: .fail, pair: "p5"),
            fake("IMG_6.JPG", localDate(2024, 3, 6), try jpegData(seed: 6)),
        ])
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_6.JPG"])
    }

    // TC-001-23
    @Test func deletionRecorded() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(3))
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 3)
        await src.set(deleteFailures: ["IMG_2.JPG"])

        let result = await runDelete(set, lib, src)
        #expect(handles(result.deleted) == ["IMG_1.JPG", "IMG_3.JPG"])
        #expect(result.failed.map(\.0.catalogItem.handle) == ["IMG_2.JPG"])

        let rows = try indexRows(lib, deviceID: devA, set.items.map(\.catalogItem))
        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0.originalFilename, $0) })
        #expect(byName["IMG_1.JPG"]?.deletedFromDeviceAt == fixedNow)
        #expect(byName["IMG_2.JPG"]?.deletedFromDeviceAt == nil)
        #expect(byName["IMG_3.JPG"]?.deletedFromDeviceAt == fixedNow)

        let entries = try deletedEntries(lib)
        #expect(entries.count == 2)
        let expected = set.items.filter { $0.catalogItem.handle != "IMG_2.JPG" }
        #expect(Set(entries.map(\.key)) == Set(expected.compactMap(\.record.deviceFileKey)))
        #expect(Set(entries.map(\.sha)) == Set(expected.map(\.record.sha256)))
        #expect(entries.allSatisfy { $0.at == fixedNow })
    }

    // EC-001-6
    @Test func iCloudItemNeverEligible() async throws {
        let lib = try makeLibrary()
        let src = source([
            fake("IMG_1.JPG", localDate(2024, 3, 1), try jpegData(seed: 1), behavior: .fail),
            fake("IMG_2.JPG", localDate(2024, 3, 2), try jpegData(seed: 2)),
        ])
        let r = try await importAll(lib, src)
        #expect(r.notOnDevice.map(\.handle) == ["IMG_1.JPG"])
        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_2.JPG"])
    }

    @Test func alreadyDeletedNotEligibleAgain() async throws {
        let lib = try makeLibrary()
        let items = try photos(3)
        let src = source(items)
        try await importAll(lib, src)
        let result = await runDelete(try await eligible(lib, src), lib, src)
        #expect(result.deleted.count == 3)

        // The device still lists the same items (e.g. a stale catalog).
        await src.setItems(items)
        let again = try await eligible(lib, src)
        #expect(again.items.isEmpty)
        #expect(again.totalBytes == 0)
    }

    @Test func itemsGoneFromDeviceAreSkipped() async throws {
        let lib = try makeLibrary()
        let items = try photos(3)
        let src = source(items)
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 3)

        await src.setItems(Array(items.dropFirst()))
        let result = await runDelete(set, lib, src)
        #expect(handles(result.deleted) == ["IMG_2.JPG", "IMG_3.JPG"])
        #expect(result.failed.isEmpty)
        #expect(result.missing.isEmpty)
        #expect(result.mismatched.isEmpty)
        #expect(await src.deletedHandles.sorted() == ["IMG_2.JPG", "IMG_3.JPG"])
    }

    // Review Focus 5
    @Test func deleteUsesFreshCatalogHandles() async throws {
        let lib = try makeLibrary()
        let items = try photos(3)
        let src = source(items)
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 3)

        // Reconnect: same names, sizes, dates (same device_file_key) but new handles.
        let renewed = items.map { item -> FakeItem in
            let c = item.catalog
            return FakeItem(
                catalog: CatalogItem(
                    handle: "new-\(c.handle)", fileName: c.fileName, catalogSize: c.catalogSize,
                    creationDate: c.creationDate, uti: c.uti, livePairKey: c.livePairKey),
                bytes: item.bytes)
        }
        await src.setItems(renewed)

        let result = await runDelete(set, lib, src)
        #expect(result.deleted.count == 3)
        #expect(result.failed.isEmpty)
        #expect(await src.deletedHandles.sorted() == ["new-IMG_1.JPG", "new-IMG_2.JPG", "new-IMG_3.JPG"])
    }

    // FM1 / SEC-4: two items with the same name, size and creation second share a key.
    @Test func duplicateKeyNeverEligible() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 7)
        let bytes = try jpegData(seed: 7)
        let first = fake("IMG_7.JPG", created, bytes, handle: "h-a")
        let twin = fake("IMG_7.JPG", created, bytes, handle: "h-b")
        let other = fake("IMG_8.JPG", localDate(2024, 3, 8), try jpegData(seed: 8))
        let src = source([first, other])
        try await importAll(lib, src)

        await src.setItems([first, twin, other])
        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_8.JPG"])
    }

    @Test func freshCatalogTwinBlocksDelete() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 7)
        let bytes = try jpegData(seed: 7)
        let first = fake("IMG_7.JPG", created, bytes, handle: "h-a")
        let twin = fake("IMG_7.JPG", created, bytes, handle: "h-b")
        let other = fake("IMG_8.JPG", localDate(2024, 3, 8), try jpegData(seed: 8))
        let src = source([first, other])
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(handles(set.items) == ["IMG_8.JPG", "h-a"])

        // A twin with the same key appears between plan and run.
        await src.setItems([first, twin, other])
        let result = await runDelete(set, lib, src)
        #expect(await src.deletedHandles == ["IMG_8.JPG"])
        #expect(handles(result.deleted) == ["IMG_8.JPG"])
        let dup = result.failed.filter { $0.1 == "Duplicate item on iPhone; not deleted for safety" }
        #expect(dup.count == 1)
        #expect(dup.first?.0.catalogItem.fileName == "IMG_7.JPG")
    }

    // M9.1 (migrated to sidecars): between plan and run the still gains a sidecar that is not
    // in the library (an edit made on the phone). Deleting the still would delete it too.
    @Test func halfPresentLivePairNotDeleted() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let live = try livePhoto("IMG_5", created, seed: 5)
        let other = fake("IMG_6.JPG", localDate(2024, 3, 6), try jpegData(seed: 6))
        let src = source([live, other])
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 2)

        let edited = try livePhoto("IMG_5", created, seed: 5, aae: Data("<plist>edit</plist>".utf8))
        await src.setItems([edited, other])
        let result = await runDelete(set, lib, src)
        #expect(await src.deletedHandles == ["IMG_6.JPG"])
        #expect(handles(result.deleted) == ["IMG_6.JPG"])
        #expect(result.failed.map(\.0.catalogItem.handle) == ["IMG_5.HEIC"])
    }

    @Test func emptySetDeletesNothing() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(2))
        let set = try await eligible(lib, src)
        #expect(set.items.isEmpty)
        #expect(set.totalBytes == 0)

        let result = await runDelete(set, lib, src)
        #expect(result.deleted.isEmpty)
        #expect(result.mismatched.isEmpty)
        #expect(result.missing.isEmpty)
        #expect(result.failed.isEmpty)
        #expect(await src.deletedHandles.isEmpty)
        #expect(try deletedEntries(lib).isEmpty)
    }

    // M8.5: twins A, B; only one is imported (Oldest 1); the user deletes it on the phone.
    // The other twin was never imported: it must not be deletable and must be offered again.
    @Test func remainingTwinNeverImportedStaysSafe() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 7)
        let bytes = try jpegData(seed: 7)
        let a = fake("IMG_7.JPG", created, bytes, handle: "h-a")
        let b = fake("IMG_7.JPG", created, bytes, handle: "h-b")
        let src = source([a, b])
        let plan = try await planOldest(1, src, library: lib)
        #expect(plan.selected.count == 1)
        let importedHandle = try #require(plan.selected.first?.handle)
        let r = await ImportExecutor(library: lib, source: src, inspector: StubInspector()).run(plan)
        #expect(r.copied == 1)
        let row = try #require(try lib.index.items(
            deviceFileKeys: try lib.index.knownDeviceFileKeys(deviceID: devA)).first)

        // The imported twin is deleted on the phone; only the other one is left.
        let remaining = importedHandle == "h-a" ? b : a
        await src.setItems([remaining])
        #expect(try await eligible(lib, src).items.isEmpty)
        let next = try await planAll(src, library: lib)
        #expect(next.newItems.map(\.handle) == [remaining.catalog.handle])

        // Even a stale set pairing the remaining twin with the imported row deletes nothing.
        let stale = EligibleSet(items: [EligibleItem(catalogItem: remaining.catalog, record: row)])
        _ = await runDelete(stale, lib, src)
        #expect(await src.deletedHandles.isEmpty)

        // Importing it now still leaves the key ineligible: a twin row exists for it.
        let r2 = await ImportExecutor(library: lib, source: src, inspector: StubInspector()).run(next)
        #expect(r2.session.status == .completed)
        #expect(try await eligible(lib, src).items.isEmpty)
    }

    // M8.5: twin B is iCloud-only, A is imported, then A is deleted on the phone.
    @Test func remainingTwinAfterICloudSkipStaysSafe() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 7)
        let bytes = try jpegData(seed: 7)
        let a = fake("IMG_7.JPG", created, bytes, handle: "h-a")
        let b = fake("IMG_7.JPG", created, bytes, behavior: .fail, handle: "h-b")
        let src = source([a, b])
        let r = try await importAll(lib, src)
        #expect(r.copied == 1)

        await src.setItems([fake("IMG_7.JPG", created, bytes, handle: "h-b")])
        #expect(try await eligible(lib, src).items.isEmpty)
        let next = try await planAll(src, library: lib)
        #expect(next.selected.map(\.handle) == ["h-b"])
    }

    // M8.5: a row `<key>#…` for this device makes the plain key ineligible, also at run time.
    @Test func twinMarkerRowBlocksDelete() async throws {
        let lib = try makeLibrary()
        let src = source(try photos(1))
        try await importAll(lib, src)
        let set = try await eligible(lib, src)
        #expect(set.items.count == 1)

        var marker = try #require(set.items.first).record
        marker.id = nil
        marker.deviceFileKey = (marker.deviceFileKey ?? "") + "#h-other"
        try lib.index.insertItem(marker)

        #expect(try await eligible(lib, src).items.isEmpty)
        let result = await runDelete(set, lib, src)
        #expect(await src.deletedHandles.isEmpty)
        #expect(result.failed.map(\.1) == ["Duplicate item on iPhone; not deleted for safety"])
    }

    // M8.5: "1 item" in the confirmation.
    @Test func confirmationSingular() {
        let c = DeletionConfirmation(count: 1, bytes: 1_000)
        #expect(c.message.hasPrefix("Delete 1 item ("))
    }
}
