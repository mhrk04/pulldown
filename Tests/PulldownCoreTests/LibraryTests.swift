import Foundation
import Testing
@testable import PulldownCore

/// Creates a unique empty temp directory.
private func makeTempDir(_ label: String = "lib") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Normalizes a URL path so /var and /private/var compare equal.
private func norm(_ url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
}

private func exists(_ url: URL, directory: Bool? = nil) -> Bool {
    var isDir: ObjCBool = false
    let ok = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    guard ok else { return false }
    if let directory { return isDir.boolValue == directory }
    return true
}

/// A fresh UserDefaults suite; call `cleanup()` when done.
private struct TestDefaults {
    let name = "pulldown-test-\(UUID().uuidString)"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    func cleanup() { defaults.removePersistentDomain(forName: name) }
}

private struct LibraryJSON: Decodable {
    let id: String
    let schemaVersion: Int
}

@Suite struct LibraryTests {
    // TC-001-1
    @Test func createsLayout() throws {
        let parent = try makeTempDir()
        let lib = try Library.create(inParent: parent)

        #expect(lib.root.lastPathComponent == "Pulldown Library")
        #expect(Library.folderName == "Pulldown Library")
        #expect(norm(lib.root) == norm(parent.appendingPathComponent("Pulldown Library")))

        let meta = lib.root.appendingPathComponent(".pulldown")
        #expect(exists(lib.root.appendingPathComponent("Originals"), directory: true))
        #expect(exists(meta.appendingPathComponent("index.sqlite"), directory: false))
        #expect(exists(meta.appendingPathComponent("manifest.jsonl"), directory: false))
        #expect(exists(meta.appendingPathComponent("library.json"), directory: false))
        #expect(exists(meta.appendingPathComponent("incoming"), directory: true))
        #expect(exists(meta.appendingPathComponent("thumbs"), directory: true))

        #expect(norm(lib.originalsURL) == norm(lib.root.appendingPathComponent("Originals")))
        #expect(norm(lib.incomingURL) == norm(meta.appendingPathComponent("incoming")))
        #expect(norm(lib.thumbsURL) == norm(meta.appendingPathComponent("thumbs")))
        #expect(norm(lib.manifestURL) == norm(meta.appendingPathComponent("manifest.jsonl")))
        #expect(norm(lib.indexURL) == norm(meta.appendingPathComponent("index.sqlite")))

        let data = try Data(contentsOf: meta.appendingPathComponent("library.json"))
        let json = try JSONDecoder().decode(LibraryJSON.self, from: data)
        let id = try #require(UUID(uuidString: json.id))
        #expect(id == lib.id)
        #expect(json.schemaVersion == 1)
    }

    @Test func createTwiceReopens() throws {
        let parent = try makeTempDir()
        let first = try Library.create(inParent: parent)
        let second = try Library.create(inParent: parent)
        #expect(first.id == second.id)
        #expect(norm(first.root) == norm(second.root))
    }

    // TC-001-1b
    @Test func locationPersists() throws {
        let td = TestDefaults()
        defer { td.cleanup() }
        let lib = try Library.create(inParent: try makeTempDir())

        try LibraryLocationStore(defaults: td.defaults).save(lib.root)
        let resolution = LibraryLocationStore(defaults: td.defaults).resolve()
        guard case .available(let url) = resolution else {
            Issue.record("expected .available, got \(resolution)")
            return
        }
        #expect(norm(url) == norm(lib.root))
    }

    @Test func resolveNoneWhenNeverSaved() {
        let td = TestDefaults()
        defer { td.cleanup() }
        #expect(LibraryLocationStore(defaults: td.defaults).resolve() == .none)
    }

    // TC-001-2
    @Test func missingDriveIsUnavailable() throws {
        let td = TestDefaults()
        defer { td.cleanup() }
        let parent = try makeTempDir()
        let lib = try Library.create(inParent: parent)
        let savedPath = lib.root.path

        try LibraryLocationStore(defaults: td.defaults).save(lib.root)
        try FileManager.default.removeItem(at: parent)

        let resolution = LibraryLocationStore(defaults: td.defaults).resolve()
        guard case .unavailable(let volumeName, let path) = resolution else {
            Issue.record("expected .unavailable, got \(resolution)")
            return
        }
        #expect(!volumeName.isEmpty)
        #expect(norm(URL(fileURLWithPath: path)) == norm(URL(fileURLWithPath: savedPath)))
    }

    // TC-001-3
    @Test func openExistingUntouched() throws {
        let lib = try Library.create(inParent: try makeTempDir())
        let month = lib.originalsURL.appendingPathComponent("2024/2024-03", isDirectory: true)
        try FileManager.default.createDirectory(at: month, withIntermediateDirectories: true)
        for (i, name) in ["IMG_1.HEIC", "IMG_2.JPG", "IMG_3.MOV"].enumerated() {
            try Data(repeating: UInt8(i + 1), count: 100 * (i + 1))
                .write(to: month.appendingPathComponent(name))
        }

        struct Snapshot: Equatable { let path: String; let size: Int; let mtime: Date }
        func snapshot() throws -> [Snapshot] {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            let e = try #require(FileManager.default.enumerator(
                at: lib.originalsURL, includingPropertiesForKeys: keys))
            var out: [Snapshot] = []
            for case let url as URL in e {
                let v = try url.resourceValues(forKeys: Set(keys))
                guard v.isRegularFile == true else { continue }
                out.append(Snapshot(path: norm(url), size: v.fileSize ?? -1,
                                    mtime: v.contentModificationDate ?? .distantPast))
            }
            return out.sorted { $0.path < $1.path }
        }

        let before = try snapshot()
        #expect(before.count == 3)
        let reopened = try Library.open(at: lib.root)
        #expect(reopened.id == lib.id)
        let after = try snapshot()
        #expect(after == before)
    }

    @Test func openRejectsNonLibrary() throws {
        let dir = try makeTempDir()
        #expect(throws: LibraryError.notALibrary) {
            _ = try Library.open(at: dir)
        }
    }

    @Test func openRejectsFutureSchema() throws {
        let lib = try Library.create(inParent: try makeTempDir())
        let jsonURL = lib.root.appendingPathComponent(".pulldown/library.json")
        let body = #"{"id": "\#(lib.id.uuidString)", "schemaVersion": 99}"#
        try Data(body.utf8).write(to: jsonURL)
        #expect(throws: LibraryError.unsupportedSchema(99)) {
            _ = try Library.open(at: lib.root)
        }
    }

    // TC-001-14
    @Test func openCleansIncoming() throws {
        let lib = try Library.create(inParent: try makeTempDir())
        try Data("junk".utf8).write(to: lib.incomingURL.appendingPathComponent("partial-1.tmp"))
        try Data("junk".utf8).write(to: lib.incomingURL.appendingPathComponent("partial-2.tmp"))

        let reopened = try Library.open(at: lib.root)
        #expect(exists(reopened.incomingURL, directory: true))
        let contents = try FileManager.default.contentsOfDirectory(atPath: reopened.incomingURL.path)
        #expect(contents.isEmpty)
    }

    // EC-001-8
    @Test func movedLibraryResolvesAfterMove() throws {
        let td = TestDefaults()
        defer { td.cleanup() }
        let lib = try Library.create(inParent: try makeTempDir())
        try LibraryLocationStore(defaults: td.defaults).save(lib.root)

        let newParent = try makeTempDir("moved")
        let newRoot = newParent.appendingPathComponent(Library.folderName, isDirectory: true)
        try FileManager.default.moveItem(at: lib.root, to: newRoot)

        let store = LibraryLocationStore(defaults: td.defaults)
        guard case .available(let first) = store.resolve() else {
            Issue.record("expected .available after move")
            return
        }
        #expect(norm(first) == norm(newRoot))

        guard case .available(let second) = LibraryLocationStore(defaults: td.defaults).resolve() else {
            Issue.record("expected .available on second resolve")
            return
        }
        #expect(norm(second) == norm(newRoot))
    }
}
