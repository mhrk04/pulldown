import Foundation
import Testing
@testable import PulldownCore

private typealias FakeItem = FakePhotoSource.FakeItem

private let devA = "dev-A"

/// A FakeItem whose catalog size equals its byte count.
private func fake(
    _ name: String, _ created: Date, _ bytes: Data, behavior: FakePhotoSource.FakeBehavior = .ok,
    pair: String? = nil, handle: String? = nil, size: Int64? = nil
) -> FakeItem {
    FakeItem(
        name: name, size: size ?? Int64(bytes.count), created: created, bytes: bytes,
        behavior: behavior, livePairKey: pair, handle: handle,
        uti: name.uppercased().hasSuffix(".MOV") ? "com.apple.quicktime-movie" : "public.jpeg")
}

private typealias FakeSidecar = FakePhotoSource.FakeSidecar

/// A Live Photo still `<base>.HEIC` with a `<base>.MOV` sidecar and, if `aae` is given, a
/// `<base>.AAE` edit sidecar. Sidecar handles are `<handle>/mov` and `<handle>/aae`.
private func livePhoto(
    _ base: String, _ created: Date, still: Data, mov: Data, aae: Data? = nil,
    behavior: FakePhotoSource.FakeBehavior = .ok,
    movBehavior: FakePhotoSource.SidecarBehavior = .ok,
    aaeBehavior: FakePhotoSource.SidecarBehavior = .ok, handle: String? = nil
) -> FakeItem {
    let h = handle ?? "\(base).HEIC"
    var sidecars = [FakeSidecar(name: "\(base).MOV", kind: .liveVideo, bytes: mov, behavior: movBehavior, handle: "\(h)/mov")]
    if let aae {
        sidecars.append(FakeSidecar(name: "\(base).AAE", kind: .adjustment, bytes: aae, behavior: aaeBehavior, handle: "\(h)/aae"))
    }
    return FakeItem(
        name: "\(base).HEIC", size: Int64(still.count), created: created, bytes: still,
        behavior: behavior, handle: h, uti: "public.heic", sidecars: sidecars)
}

private let movBytes = Data("MOV fake movie bytes".utf8)
private let aaeBytes = Data("<plist>adjustments</plist>".utf8)

private func source(_ items: [FakeItem], device: String = devA) -> FakePhotoSource {
    FakePhotoSource(deviceID: device, name: "iPhone \(device)", items: items)
}

/// Plans everything new from `src` and runs it to completion.
private func importAll(
    _ lib: Library, _ src: FakePhotoSource,
    inspector: any MediaInspecting = StubInspector(),
    progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
) async throws -> ImportSessionResult {
    let plan = try await planAll(src, library: lib)
    let executor = ImportExecutor(library: lib, source: src, inspector: inspector)
    return await executor.run(plan, progress: progress)
}

private func allRows(_ lib: Library, _ src: FakePhotoSource) async throws -> [ItemRecord] {
    try indexRows(lib, deviceID: src.deviceID, try await src.catalog())
}

private func originals(_ lib: Library) -> [String] { regularFiles(under: lib.originalsURL) }
private func incoming(_ lib: Library) -> [String] { regularFiles(under: lib.incomingURL) }

private func folder(_ date: Date) -> String {
    FileNamer.folder(for: date, calendar: .current)
}

@Suite struct ImportExecutorTests {
    // TC-001-7
    @Test func datedFolderFromExif() async throws {
        let lib = try makeLibrary()
        let a = source([fake("IMG_1.JPG", localDate(2025, 1, 1),
                             try jpegData(date: "2024:03:05 10:20:30", seed: 1))])
        let r1 = try await importAll(lib, a, inspector: MediaInspector())
        #expect(r1.copied == 1)
        #expect(originals(lib) == ["2024/2024-03/IMG_1.JPG"])
        #expect(try await allRows(lib, a).map(\.relativePath) == ["Originals/2024/2024-03/IMG_1.JPG"])

        // No capture date in the media: the catalog date decides the folder.
        let b = source([fake("IMG_2.JPG", localDate(2025, 1, 15), try jpegData(seed: 2))])
        let r2 = try await importAll(lib, b, inspector: StubInspector())
        #expect(r2.copied == 1)
        #expect(originals(lib).contains("2025/2025-01/IMG_2.JPG"))
    }

    // TC-001-8
    @Test func collisionDifferentContent() async throws {
        let lib = try makeLibrary()
        let dir = lib.originalsURL.appendingPathComponent("2024/2024-03", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let existing = try jpegData(seed: 99)
        let existingURL = dir.appendingPathComponent("IMG_1.JPG")
        try existing.write(to: existingURL)

        let incomingBytes = try jpegData(seed: 1)
        let src = source([fake("IMG_1.JPG", localDate(2024, 3, 5), incomingBytes)])
        let r = try await importAll(lib, src)

        #expect(r.copied == 1)
        #expect(try Data(contentsOf: existingURL) == existing)
        let written = dir.appendingPathComponent("IMG_1-1.JPG")
        #expect(try Data(contentsOf: written) == incomingBytes)
        #expect(try await allRows(lib, src).map(\.relativePath) == ["Originals/2024/2024-03/IMG_1-1.JPG"])
    }

    // TC-001-9
    @Test func contentDedupSameBatch() async throws {
        let lib = try makeLibrary()
        let bytes = try jpegData(seed: 3)
        let src = source([
            fake("IMG_1.JPG", localDate(2024, 3, 5), bytes),
            fake("IMG_2.JPG", localDate(2024, 3, 6), bytes),
        ])
        let r = try await importAll(lib, src)
        #expect(originals(lib).count == 1)
        let rows = try await allRows(lib, src)
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.relativePath)).count == 1)
        #expect(r.session.deduplicated == 1)
        #expect(r.copied == 1)
    }

    // TC-001-10
    @Test func undecodableNotRecorded() async throws {
        let lib = try makeLibrary()
        let src = source([fake("IMG_1.JPG", localDate(2024, 3, 5), Data("BAD not an image".utf8))])
        let r = try await importAll(lib, src, inspector: MediaInspector())
        #expect(r.failed.map(\.item.handle) == ["IMG_1.JPG"])
        #expect(try lib.index.itemCount() == 0)
        let imported = try manifestEntries(lib).filter {
            if case .imported = $0 { return true } else { return false }
        }
        #expect(imported.isEmpty)
        #expect(originals(lib).isEmpty)
        #expect(incoming(lib).isEmpty)
    }

    // TC-001-10b
    @Test func rowsMatchDiskAndManifest() async throws {
        let lib = try makeLibrary()
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let src = source(try (1...3).map {
            fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0))
        })
        let plan = try await planAll(src, library: lib)
        let executor = ImportExecutor(
            library: lib, source: src, inspector: StubInspector(), now: { fixedNow })
        let r = await executor.run(plan, progress: { _ in })
        #expect(r.copied == 3)

        let rows = try await allRows(lib, src)
        #expect(rows.count == 3)
        for row in rows {
            #expect(row.verifiedAt == fixedNow)
            let onDisk = try sha256(of: lib.root.appendingPathComponent(row.relativePath))
            #expect(row.sha256 == onDisk)
        }
        let importedKeys: [String] = try manifestEntries(lib).compactMap {
            if case .imported(let rec) = $0 { return rec.deviceFileKey } else { return nil }
        }
        #expect(importedKeys.count == 3)
        #expect(Set(importedKeys) == Set(rows.compactMap(\.deviceFileKey)))
    }

    // TC-001-11
    @Test func reimportCopiesNothing() async throws {
        let lib = try makeLibrary()
        let src = source(try (1...4).map {
            fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0))
        })
        let first = try await importAll(lib, src)
        #expect(first.copied == 4)

        let again = try await planAll(src, library: lib)
        #expect(again.selected.isEmpty)
        let second = await ImportExecutor(library: lib, source: src, inspector: StubInspector())
            .run(again, progress: { _ in })
        #expect(second.copied == 0)
        #expect(!originals(lib).contains { $0.contains("-1") })
        #expect(originals(lib).count == 4)
    }

    // TC-001-12a
    @Test func progressMonotonic() async throws {
        let lib = try makeLibrary()
        let src = source(try (1...4).map {
            fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0))
        })
        let recorder = ProgressRecorder()
        _ = try await importAll(lib, src, progress: { recorder.record($0) })

        let events = recorder.events
        #expect(events.map(\.completedItems) == [1, 2, 3, 4])
        #expect(events.last?.totalItems == 4)
        let bytes = events.map(\.completedBytes)
        #expect(zip(bytes, bytes.dropFirst()).allSatisfy { $0 <= $1 })
        #expect((events.last?.bytesPerSecond ?? 0) > 0)
    }

    // TC-001-12b
    @Test func cancelIsClean() async throws {
        let lib = try makeLibrary()
        let src = source(try (1...8).map {
            fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0))
        })
        let plan = try await planAll(src, library: lib)
        let executor = ImportExecutor(library: lib, source: src, inspector: StubInspector())
        let r = await executor.run(plan, progress: { p in
            if p.completedItems == 2 { executor.requestCancel() }
        })

        #expect(r.session.status == .cancelled)
        let rows = try await allRows(lib, src)
        #expect((2...3).contains(rows.count))
        for row in rows {
            #expect(FileManager.default.fileExists(
                atPath: lib.root.appendingPathComponent(row.relativePath).path))
        }
        #expect(incoming(lib).isEmpty)
        #expect(originals(lib).count == Set(rows.map(\.relativePath)).count)
    }

    // TC-001-13
    @Test func disconnectThenResume() async throws {
        let lib = try makeLibrary()
        let src = source(try (1...6).map {
            fake("IMG_\($0).JPG", localDate(2024, 3, $0), try jpegData(seed: $0))
        })
        await src.set(disconnectAfterDownloads: 3)
        let first = try await importAll(lib, src)
        #expect(first.session.status == .interrupted)
        #expect(first.copied == 3)
        #expect(try lib.index.session(id: first.session.id)?.status == .interrupted)
        let lastSession = try manifestEntries(lib).compactMap { entry -> SessionRecord? in
            if case .session(let s) = entry, s.id == first.session.id { return s } else { return nil }
        }.last
        #expect(lastSession?.status == .interrupted)

        await src.setConnected(true)
        await src.set(disconnectAfterDownloads: nil)
        let resume = try await planAll(src, library: lib)
        #expect(resume.selected.count == 3)
        let second = await ImportExecutor(library: lib, source: src, inspector: StubInspector())
            .run(resume, progress: { _ in })
        #expect(second.copied == 3)

        #expect(try lib.index.itemCount() == 6)
        let rows = try await allRows(lib, src)
        #expect(Set(rows.compactMap(\.deviceFileKey)).count == 6)
        #expect(!originals(lib).contains { $0.contains("-1") })
    }

    // TC-001-15
    @Test func crashWindowReusesIdenticalFile() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let bytes = try jpegData(seed: 7)
        let dir = lib.originalsURL.appendingPathComponent(folder(created), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try bytes.write(to: dir.appendingPathComponent("IMG_A.JPG"))

        let src = source([fake("IMG_A.JPG", created, bytes)])
        let r = try await importAll(lib, src)
        #expect(r.copied == 1)
        #expect(originals(lib) == ["\(folder(created))/IMG_A.JPG"])
        #expect(try await allRows(lib, src).map(\.relativePath) == ["Originals/\(folder(created))/IMG_A.JPG"])
    }

    // TC-001-17
    @Test func iCloudOnlySkipped() async throws {
        let lib = try makeLibrary()
        let src = source([
            fake("IMG_1.JPG", localDate(2024, 3, 1), try jpegData(seed: 1), behavior: .fail),
            fake("IMG_2.JPG", localDate(2024, 3, 2), try jpegData(seed: 2), behavior: .zeroBytes),
            fake("IMG_3.JPG", localDate(2024, 3, 3), try jpegData(seed: 3)),
        ])
        let r = try await importAll(lib, src)
        #expect(Set(r.notOnDevice.map(\.handle)) == ["IMG_1.JPG", "IMG_2.JPG"])
        #expect(r.session.skippedICloud == 2)
        #expect(try lib.index.itemCount() == 1)
        #expect(r.failed.isEmpty)
        #expect(incoming(lib).isEmpty)
    }

    // TC-001-18, EC-001-7
    @Test func convertedTransferImports() async throws {
        let lib = try makeLibrary()
        let src = source(try (1...3).map { n in
            let jpg = try jpegData(seed: n)
            #expect(Int64(jpg.count) != 2_000_000)
            return FakeItem(
                name: "IMG_\(n).HEIC", size: 2_000_000, created: localDate(2024, 3, n),
                bytes: Data(), behavior: .converted(ext: "JPG", bytes: jpg), uti: "public.heic")
        })
        let r = try await importAll(lib, src)
        #expect(r.copied == 3)
        #expect(r.notOnDevice.isEmpty)
        #expect(r.session.convertedByDevice == true)
        let files = originals(lib)
        #expect(files.count == 3)
        #expect(files.allSatisfy { $0.hasSuffix(".JPG") })

        let catalog = try await src.catalog()
        let rows = try await allRows(lib, src)
        #expect(Set(rows.compactMap(\.deviceFileKey))
                == Set(catalog.map { deviceFileKey(deviceID: devA, item: $0) }))

        #expect(try await planAll(src, library: lib).newItems.isEmpty)
    }

    // EC-001-3
    @Test func midWriteDisconnectLeavesNoPartial() async throws {
        let lib = try makeLibrary()
        let src = source([
            fake("IMG_1.JPG", localDate(2024, 3, 1), try jpegData(seed: 1)),
            fake("IMG_2.JPG", localDate(2024, 3, 2), try jpegData(seed: 2), behavior: .disconnectMidWrite),
            fake("IMG_3.JPG", localDate(2024, 3, 3), try jpegData(seed: 3)),
        ])
        let r = try await importAll(lib, src)
        #expect(r.session.status == .interrupted)
        #expect(originals(lib) == ["\(folder(localDate(2024, 3, 1)))/IMG_1.JPG"])
        #expect(incoming(lib).isEmpty)
        #expect(try lib.index.itemCount() == 1)
    }

    // EC-001-4
    @Test func samePhotoTwoPhones() async throws {
        let lib = try makeLibrary()
        let bytes = try jpegData(seed: 5)
        let a = source([fake("IMG_1.JPG", localDate(2024, 3, 5), bytes)], device: "dev-A")
        let b = source([fake("IMG_1.JPG", localDate(2024, 3, 5), bytes)], device: "dev-B")
        _ = try await importAll(lib, a)
        _ = try await importAll(lib, b)

        #expect(originals(lib) == ["\(folder(localDate(2024, 3, 5)))/IMG_1.JPG"])
        let rows = try await allRows(lib, a) + allRows(lib, b)
        #expect(rows.count == 2)
        #expect(Set(rows.compactMap(\.sourceDeviceID)) == ["dev-A", "dev-B"])
        #expect(Set(rows.map(\.relativePath)).count == 1)
    }

    // EC-001-12
    @Test func sameNameSameBatch() async throws {
        let one = try jpegData(seed: 11)
        let two = try jpegData(seed: 12)

        func mapping() async throws -> [String: String] {
            let lib = try makeLibrary()
            let src = source([
                fake("IMG_1.JPG", localDate(2024, 3, 5), one, handle: "h1"),
                fake("IMG_1.JPG", localDate(2024, 3, 6), two, handle: "h2"),
            ])
            let r = try await importAll(lib, src)
            #expect(r.copied == 2)
            var out: [String: String] = [:]
            for item in try await src.catalog() {
                let row = try lib.index.items(deviceFileKeys: [deviceFileKey(deviceID: devA, item: item)])
                out[item.handle] = row.first.map { URL(fileURLWithPath: $0.relativePath).lastPathComponent }
            }
            return out
        }

        let first = try await mapping()
        #expect(first == ["h1": "IMG_1.JPG", "h2": "IMG_1-1.JPG"])
        #expect(try await mapping() == first)
    }

    // Review Focus 2: drive write failure mid-import.
    @Test func driveWriteFailureInterrupts() async throws {
        let lib = try makeLibrary()
        let d1 = localDate(2024, 3, 5), d2 = localDate(2024, 4, 5), d3 = localDate(2024, 5, 5)
        let locked = lib.originalsURL.appendingPathComponent(folder(d2), isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        }

        let src = source([
            fake("IMG_1.JPG", d1, try jpegData(seed: 1)),
            fake("IMG_2.JPG", d2, try jpegData(seed: 2)),
            fake("IMG_3.JPG", d3, try jpegData(seed: 3)),
        ])
        let r = try await importAll(lib, src)
        #expect(r.session.status == .interrupted)
        #expect(incoming(lib).isEmpty)
        #expect(try lib.index.itemCount() == 1)
        #expect(!originals(lib).contains { $0.hasPrefix(folder(d3)) })
    }

    @Test func sessionLifecycleInManifest() async throws {
        let lib = try makeLibrary()
        let src = source([fake("IMG_1.JPG", localDate(2024, 3, 5), try jpegData(seed: 1))])
        let r = try await importAll(lib, src)
        let sessions: [SessionRecord] = try manifestEntries(lib).compactMap {
            if case .session(let s) = $0 { return s } else { return nil }
        }
        #expect(sessions.first?.status == .running)
        #expect(sessions.last?.status == .completed)
        #expect(sessions.first?.id == r.session.id)
        #expect(sessions.last?.id == r.session.id)
        #expect(try lib.index.session(id: r.session.id)?.status == .completed)
    }

    // M9.1 (migrated from two top-level items to a still with a MOV sidecar): real decoders.
    @Test func livePairKinds() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let src = source([
            livePhoto("IMG_5", created, still: try jpegData(seed: 5), mov: try await movData(seconds: 1)),
            // A "video" sidecar that is not a movie fails verification.
            livePhoto("IMG_6", created, still: try jpegData(seed: 6), mov: try jpegData(seed: 66)),
        ])
        let r = try await importAll(lib, src, inspector: MediaInspector())
        #expect(r.copied == 1)
        #expect(r.failed.map(\.item.handle) == ["IMG_6.HEIC"])
        let key = deviceFileKey(deviceID: devA, item: try #require(try await src.catalog().first))
        let rows = try lib.index.items(deviceFileKeys: [key, key + "|sidecar:liveVideo"])
        let byName = Dictionary(uniqueKeysWithValues: rows.map {
            (URL(fileURLWithPath: $0.relativePath).lastPathComponent, $0)
        })
        #expect(byName["IMG_5.HEIC"]?.mediaKind == .livePhotoStill)
        #expect(byName["IMG_5.MOV"]?.mediaKind == .livePhotoVideo)
        #expect(byName["IMG_5.MOV"]?.durationSeconds != nil)
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.livePairKey)) == ["live:" + key])
        #expect(!originals(lib).contains { $0.contains("IMG_6") })
    }

    // M9.1: a still with a Live video and an edit file is imported as one group.
    @Test func sidecarImport() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let still = try jpegData(seed: 5)
        let src = source([livePhoto("IMG_5", created, still: still, mov: movBytes, aae: aaeBytes)])
        let r = try await importAll(lib, src)
        #expect(r.copied == 1)
        #expect(r.failed.isEmpty)
        #expect(r.session.bytes == Int64(still.count + movBytes.count + aaeBytes.count))
        let f = folder(created)
        #expect(originals(lib) == ["\(f)/IMG_5.AAE", "\(f)/IMG_5.HEIC", "\(f)/IMG_5.MOV"])
        #expect(await src.sidecarDownloads == ["IMG_5.HEIC/mov", "IMG_5.HEIC/aae"])

        let key = deviceFileKey(deviceID: devA, item: try #require(try await src.catalog().first))
        let videoKey = key + "|sidecar:liveVideo", editKey = key + "|sidecar:adjustment"
        let rows = try lib.index.items(deviceFileKeys: [key, videoKey, editKey])
        let byKey = Dictionary(uniqueKeysWithValues: rows.compactMap { r in r.deviceFileKey.map { ($0, r) } })
        #expect(byKey[key]?.mediaKind == .livePhotoStill)
        #expect(byKey[videoKey]?.mediaKind == .livePhotoVideo)
        #expect(byKey[editKey]?.mediaKind == .other)
        #expect(byKey[videoKey]?.relativePath == "Originals/\(f)/IMG_5.MOV")
        #expect(Set(rows.map(\.livePairKey)) == ["live:" + key])
        for row in rows {
            #expect(try sha256(of: lib.root.appendingPathComponent(row.relativePath)) == row.sha256)
        }
        let imported: [String] = try manifestEntries(lib).compactMap {
            if case .imported(let rec) = $0 { return rec.deviceFileKey } else { return nil }
        }
        #expect(Set(imported) == [key, videoKey, editKey])
        #expect(incoming(lib).isEmpty)
        // All parts recorded: nothing new next time.
        #expect(try await planAll(src, library: lib).newItems.isEmpty)
    }

    // M9.1: any sidecar failure fails the whole item and leaves nothing behind.
    @Test func sidecarFailureRollsBackGroup() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let src = source([
            livePhoto("IMG_1", created, still: try jpegData(seed: 1), mov: movBytes, movBehavior: .fail),
            livePhoto("IMG_2", created, still: try jpegData(seed: 2), mov: movBytes, aae: aaeBytes, aaeBehavior: .fail),
            livePhoto("IMG_3", created, still: try jpegData(seed: 3), mov: Data("BAD movie".utf8), aae: aaeBytes),
            livePhoto("IMG_4", created, still: try jpegData(seed: 4), mov: movBytes, aae: Data()),
            // The still itself is iCloud-only: that is "not on this iPhone", not a failure.
            livePhoto("IMG_5", created, still: try jpegData(seed: 5), mov: movBytes, behavior: .fail),
            fake("IMG_6.JPG", created, try jpegData(seed: 6)),
        ])
        let r = try await importAll(lib, src)
        #expect(r.session.status == .completed)
        #expect(Set(r.failed.map(\.item.handle)) == ["IMG_1.HEIC", "IMG_2.HEIC", "IMG_3.HEIC", "IMG_4.HEIC"])
        #expect(r.notOnDevice.map(\.handle) == ["IMG_5.HEIC"])
        #expect(r.copied == 1)
        #expect(try lib.index.itemCount() == 1)
        #expect(originals(lib) == ["\(folder(created))/IMG_6.JPG"])
        #expect(incoming(lib).isEmpty)
        let imported = try manifestEntries(lib).filter {
            if case .imported = $0 { return true } else { return false }
        }
        #expect(imported.count == 1)
        // The failed items are offered again.
        let next = try await planAll(src, library: lib)
        #expect(next.newItems.count == 4)
        #expect(next.notOnDevice.map(\.handle) == ["IMG_5.HEIC"])
    }

    // M9.1: a name collision moves the whole group to the same suffix.
    @Test func collisionKeepsGroupNamesAligned() async throws {
        let lib = try makeLibrary()
        let d1 = localDate(2024, 3, 5), d2 = localDate(2024, 3, 6)
        let dir = lib.originalsURL.appendingPathComponent(folder(d1), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Only the video name is taken, by a different file.
        let existing = Data("someone else's movie".utf8)
        try existing.write(to: dir.appendingPathComponent("IMG_1.MOV"))

        let src = source([
            livePhoto("IMG_1", d1, still: try jpegData(seed: 1), mov: movBytes, aae: aaeBytes, handle: "h1"),
            livePhoto("IMG_1", d2, still: try jpegData(seed: 2), mov: Data("other movie".utf8),
                      aae: Data("<plist>other</plist>".utf8), handle: "h2"),
        ])
        let r = try await importAll(lib, src)
        #expect(r.copied == 2)
        let f = folder(d1)
        #expect(originals(lib) == [
            "\(f)/IMG_1-1.AAE", "\(f)/IMG_1-1.HEIC", "\(f)/IMG_1-1.MOV",
            "\(f)/IMG_1-2.AAE", "\(f)/IMG_1-2.HEIC", "\(f)/IMG_1-2.MOV",
            "\(f)/IMG_1.MOV",
        ])
        #expect(try Data(contentsOf: dir.appendingPathComponent("IMG_1.MOV")) == existing)
        // Each group's rows share one base name.
        for item in try await src.catalog() {
            let key = deviceFileKey(deviceID: devA, item: item)
            let rows = try lib.index.items(deviceFileKeys: [
                key, key + "|sidecar:liveVideo", key + "|sidecar:adjustment"])
            #expect(rows.count == 3)
            let bases = Set(rows.map { URL(fileURLWithPath: $0.relativePath).deletingPathExtension().lastPathComponent })
            #expect(bases.count == 1)
        }
    }

    // M9.1: an edit file that appears on the phone after the import is added next to the
    // existing files; the still is not copied or recorded again.
    @Test func sidecarAddedLaterCompletesGroup() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let still = try jpegData(seed: 5)
        let src = source([livePhoto("IMG_5", created, still: still, mov: movBytes)])
        _ = try await importAll(lib, src)
        await src.setItems([livePhoto("IMG_5", created, still: still, mov: movBytes, aae: aaeBytes)])

        let plan = try await planAll(src, library: lib)
        #expect(plan.newItems.count == 1)
        let r = await ImportExecutor(library: lib, source: src, inspector: StubInspector()).run(plan)
        #expect(r.copied == 1)
        #expect(r.failed.isEmpty)
        let f = folder(created)
        #expect(originals(lib) == ["\(f)/IMG_5.AAE", "\(f)/IMG_5.HEIC", "\(f)/IMG_5.MOV"])
        #expect(try lib.index.itemCount() == 3)
        let key = deviceFileKey(deviceID: devA, item: try #require(try await src.catalog().first))
        let edit = try #require(try lib.index.items(deviceFileKeys: [key + "|sidecar:adjustment"]).first)
        #expect(edit.livePairKey == "live:" + key)
        #expect(try await planAll(src, library: lib).newItems.isEmpty)
    }

    // M9.1: progress totals include sidecar bytes.
    @Test func progressCountsSidecarBytes() async throws {
        let lib = try makeLibrary()
        let still = try jpegData(seed: 1)
        let src = source([livePhoto("IMG_1", localDate(2024, 3, 5), still: still, mov: movBytes, aae: aaeBytes)])
        let recorder = ProgressRecorder()
        _ = try await importAll(lib, src, progress: { recorder.record($0) })
        let total = Int64(still.count + movBytes.count + aaeBytes.count)
        #expect(recorder.events.last?.totalBytes == total)
        #expect(recorder.events.last?.completedBytes == total)
    }

    @Test func systemVolumeSpacePositive() throws {
        let space: any VolumeSpace = SystemVolumeSpace()
        #expect(try space.availableBytes(at: try tempDir()) > 0)
    }
    // M8.2 (AC4, AC17): iCloud-only skips are remembered, retried last, and cleared on success.
    @Test func skipTrackedRetriedLastAndCleared() async throws {
        let lib = try makeLibrary()
        let skippedItem = fake("IMG_1.JPG", localDate(2024, 3, 1), try jpegData(seed: 1), behavior: .fail)
        let okItem = fake("IMG_2.JPG", localDate(2024, 3, 2), try jpegData(seed: 2))
        let src = source([skippedItem, okItem])
        let r1 = try await importAll(lib, src)
        #expect(r1.session.skippedICloud == 1)
        let key1 = deviceFileKey(deviceID: devA, item: skippedItem.catalog)
        #expect(try lib.index.skippedKeys(deviceID: devA) == [key1])
        // A newer item arrives; the skipped one is still iCloud-only.
        let newer = fake("IMG_3.JPG", localDate(2024, 3, 3), try jpegData(seed: 3))
        await src.setItems([skippedItem, okItem, newer])
        let p2 = try await planAll(src, library: lib)
        #expect(p2.newItems.map(\.fileName) == ["IMG_3.JPG"])
        #expect(p2.notOnDevice.map(\.fileName) == ["IMG_1.JPG"])
        #expect(p2.selected.map(\.fileName) == ["IMG_3.JPG", "IMG_1.JPG"])
        // Now the phone has the bytes: the retry succeeds and the skip is cleared.
        var available = skippedItem
        available.behavior = .ok
        await src.setItems([available, okItem, newer])
        let recorder = ProgressRecorder()
        let r2 = await ImportExecutor(library: lib, source: src, inspector: StubInspector())
            .run(p2) { recorder.record($0) }
        #expect(r2.copied == 2)
        #expect(r2.session.status == .completed)
        #expect(try lib.index.skippedKeys(deviceID: devA).isEmpty)
        // Retries don't count toward the totals until attempted.
        #expect(recorder.events.first?.totalItems == 1)
        #expect(recorder.events.last?.totalItems == 2)
        #expect(recorder.events.last?.completedItems == 2)
        #expect(try await planAll(src, library: lib).selected.isEmpty)
    }
    // M8.2 (AC9): a sha match whose file is gone from disk must not be reused.
    @Test func dedupWithMissingFileWritesNewFile() async throws {
        let lib = try makeLibrary()
        let bytes = try jpegData(seed: 4)
        let first = source([fake("IMG_1.JPG", localDate(2024, 3, 1), bytes)])
        _ = try await importAll(lib, first)
        let firstRow = try #require(try await allRows(lib, first).first)
        try FileManager.default.removeItem(at: lib.root.appendingPathComponent(firstRow.relativePath))
        let second = source([fake("IMG_2.JPG", localDate(2024, 3, 2), bytes)], device: "dev-B")
        let r = try await importAll(lib, second)
        #expect(r.copied == 1)
        #expect(r.session.deduplicated == 0)
        let row = try #require(try await allRows(lib, second).first)
        let url = lib.root.appendingPathComponent(row.relativePath)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: url) == bytes)
    }
    // M8.2: two distinct phone items with the same name, size and creation second.
    @Test func duplicateKeyTwinsBothImported() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 7)
        let a = fake("IMG_7.JPG", created, try jpegData(seed: 7), handle: "h-a", size: 5_000)
        let b = fake("IMG_7.JPG", created, try jpegData(seed: 77), handle: "h-b", size: 5_000)
        let other = fake("IMG_8.JPG", localDate(2024, 3, 8), try jpegData(seed: 8))
        let src = source([a, b, other])
        let r = try await importAll(lib, src)
        #expect(r.session.status == .completed)
        #expect(r.copied == 3)
        #expect(try lib.index.itemCount() == 3)
        // Every file in Originals is referenced by a row.
        let rows = try lib.index.db.query("SELECT relative_path, device_file_key FROM items")
        let paths = Set(rows.compactMap { row -> String? in
            if case .text(let p)? = row["relative_path"] { return p } else { return nil }
        })
        #expect(Set(originals(lib).map { "Originals/\($0)" }) == paths)
        #expect(paths.count == 3)
        let key = deviceFileKey(deviceID: devA, item: a.catalog)
        let keys = Set(rows.compactMap { row -> String? in
            if case .text(let k)? = row["device_file_key"] { return k } else { return nil }
        })
        // M8.5: each twin is recorded under its own `<key>#<handle>`; the plain key is unused.
        #expect(!keys.contains(key))
        #expect(keys.contains(key + "#h-a"))
        #expect(keys.contains(key + "#h-b"))
        // Neither twin may be deleted from the phone; the other item may.
        let set = try DeletionPlanner().eligible(catalog: try await src.catalog(), deviceID: devA, index: lib.index)
        #expect(set.items.map(\.catalogItem.handle) == ["IMG_8.JPG"])
        // The twins count as one logical key: nothing new on the next plan.
        #expect(try await planAll(src, library: lib).newItems.isEmpty)
    }
    // M8.5: a sha match whose stored path fails validation is not reused.
    @Test func dedupWithInvalidStoredPathWritesNewFile() async throws {
        let lib = try makeLibrary()
        let bytes = try jpegData(seed: 4)
        let first = source([fake("IMG_1.JPG", localDate(2024, 3, 1), bytes)])
        _ = try await importAll(lib, first)
        var row = try #require(try await allRows(lib, first).first)
        // A crafted row with the same sha pointing outside Originals, at a file that exists.
        try bytes.write(to: lib.root.appendingPathComponent("outside.jpg"))
        try lib.index.db.execute("DELETE FROM items")
        row.id = nil
        row.relativePath = "outside.jpg"
        try lib.index.insertItem(row)

        let second = source([fake("IMG_2.JPG", localDate(2024, 3, 2), bytes)], device: "dev-B")
        let r = try await importAll(lib, second)
        #expect(r.copied == 1)
        #expect(r.session.deduplicated == 0)
        let imported = try #require(try await allRows(lib, second).first)
        #expect(imported.relativePath.hasPrefix("Originals/"))
    }
    // M8.2 (AC14): leftovers in incoming/ are cleared when an import starts.
    @Test func incomingEmptiedAtRunStart() async throws {
        let lib = try makeLibrary()
        let stale = lib.incomingURL.appendingPathComponent("stale-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data("junk".utf8).write(to: stale.appendingPathComponent("partial.tmp"))
        try Data("junk".utf8).write(to: lib.incomingURL.appendingPathComponent("loose.tmp"))
        let src = source([fake("IMG_1.JPG", localDate(2024, 3, 1), try jpegData(seed: 1))])
        let r = try await importAll(lib, src)
        #expect(r.copied == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.incomingURL.path).isEmpty)
    }
}

