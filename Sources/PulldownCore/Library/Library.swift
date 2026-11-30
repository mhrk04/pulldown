import Foundation

public enum LibraryError: Error, Equatable {
    /// The folder has no `.pulldown/library.json`.
    case notALibrary
    /// library.json declares a schema newer than this build understands.
    case unsupportedSchema(Int)
}

/// Contents of `.pulldown/library.json`.
struct LibraryInfo: Codable {
    let id: String
    let schemaVersion: Int
}

/// An on-disk Pulldown library:
///
///     Pulldown Library/
///       Originals/
///       .pulldown/{library.json, index.sqlite, manifest.jsonl, incoming/, thumbs/}
public final class Library: @unchecked Sendable {
    public static let folderName = "Pulldown Library"
    public static let schemaVersion = 1

    public let root: URL
    public let id: UUID
    public let index: IndexStore
    public let manifest: Manifest

    public var originalsURL: URL { root.appendingPathComponent("Originals", isDirectory: true) }
    var metaURL: URL { Self.metaURL(root) }
    public var incomingURL: URL { metaURL.appendingPathComponent("incoming", isDirectory: true) }
    public var thumbsURL: URL { metaURL.appendingPathComponent("thumbs", isDirectory: true) }
    public var manifestURL: URL { metaURL.appendingPathComponent("manifest.jsonl") }
    public var indexURL: URL { metaURL.appendingPathComponent("index.sqlite") }

    private static func metaURL(_ root: URL) -> URL {
        root.appendingPathComponent(".pulldown", isDirectory: true)
    }

    private static func infoURL(_ root: URL) -> URL {
        metaURL(root).appendingPathComponent("library.json")
    }

    private init(root: URL, id: UUID) throws {
        self.root = root
        self.id = id
        let meta = Self.metaURL(root)
        self.index = try IndexStore(url: meta.appendingPathComponent("index.sqlite"))
        self.manifest = try Manifest(url: meta.appendingPathComponent("manifest.jsonl"))
    }

    /// Creates `parent/Pulldown Library`, or opens it if it already holds a library.
    public static func create(inParent parent: URL) throws -> Library {
        let root = parent.appendingPathComponent(folderName, isDirectory: true)
        let info = infoURL(root)
        if FileManager.default.fileExists(atPath: info.path) {
            return try open(at: root)
        }
        let fm = FileManager.default
        let meta = metaURL(root)
        for dir in [root.appendingPathComponent("Originals", isDirectory: true),
                    meta.appendingPathComponent("incoming", isDirectory: true),
                    meta.appendingPathComponent("thumbs", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let body = LibraryInfo(id: UUID().uuidString, schemaVersion: schemaVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(body).write(to: info, options: .atomic)
        return try open(at: root)
    }

    /// Opens an existing library. Clears leftover partial files in `incoming/`.
    /// Does not scan or hash Originals.
    public static func open(at root: URL) throws -> Library {
        let data: Data
        do {
            data = try Data(contentsOf: infoURL(root))
        } catch {
            throw LibraryError.notALibrary
        }
        let info: LibraryInfo
        do {
            info = try JSONDecoder().decode(LibraryInfo.self, from: data)
        } catch {
            throw LibraryError.notALibrary
        }
        guard info.schemaVersion <= schemaVersion else {
            throw LibraryError.unsupportedSchema(info.schemaVersion)
        }
        guard let id = UUID(uuidString: info.id) else { throw LibraryError.notALibrary }

        let fm = FileManager.default
        let meta = metaURL(root)
        let incoming = meta.appendingPathComponent("incoming", isDirectory: true)
        for dir in [root.appendingPathComponent("Originals", isDirectory: true),
                    incoming,
                    meta.appendingPathComponent("thumbs", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for item in try fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: item)
        }
        return try Library(root: root, id: id)
    }
}
