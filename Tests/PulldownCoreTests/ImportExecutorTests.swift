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
            if p.completedItems == 2 { Task { await executor.cancel() } }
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

    @Test func livePairKinds() async throws {
        let lib = try makeLibrary()
        let created = localDate(2024, 3, 5)
        let src = source([
            fake("IMG_5.HEIC", created, try jpegData(seed: 5), pair: "p5"),
            fake("IMG_5.MOV", created, try await movData(seconds: 1), pair: "p5"),
        ])
        let r = try await importAll(lib, src)
        #expect(r.copied == 2)
        let rows = try await allRows(lib, src)
        let byName = Dictionary(uniqueKeysWithValues: rows.map {
            (URL(fileURLWithPath: $0.relativePath).lastPathComponent, $0)
        })
        #expect(byName["IMG_5.HEIC"]?.mediaKind == .livePhotoStill)
        #expect(byName["IMG_5.MOV"]?.mediaKind == .livePhotoVideo)
        #expect(rows.allSatisfy { $0.livePairKey == "p5" })
    }

    @Test func systemVolumeSpacePositive() throws {
        let space: any VolumeSpace = SystemVolumeSpace()
        #expect(try space.availableBytes(at: try tempDir()) > 0)
    }
}
