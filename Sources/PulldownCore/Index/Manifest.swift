import Foundation

/// One line of `manifest.jsonl`. Encoded as a flat JSON object with a `"type"` key.
public enum ManifestEntry: Codable, Sendable, Equatable {
    case session(SessionRecord)
    case imported(ItemRecord)
    case deleted(deviceFileKey: String, sha256: String, at: Date)

    private enum CodingKeys: String, CodingKey {
        case type, record, deviceFileKey, sha256, at
    }

    private enum Kind: String, Codable {
        case session, imported, deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .session:
            self = .session(try c.decode(SessionRecord.self, forKey: .record))
        case .imported:
            self = .imported(try c.decode(ItemRecord.self, forKey: .record))
        case .deleted:
            self = .deleted(
                deviceFileKey: try c.decode(String.self, forKey: .deviceFileKey),
                sha256: try c.decode(String.self, forKey: .sha256),
                at: try c.decode(Date.self, forKey: .at)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .session(let record):
            try c.encode(Kind.session, forKey: .type)
            try c.encode(record, forKey: .record)
        case .imported(let record):
            try c.encode(Kind.imported, forKey: .type)
            try c.encode(record, forKey: .record)
        case .deleted(let deviceFileKey, let sha256, let at):
            try c.encode(Kind.deleted, forKey: .type)
            try c.encode(deviceFileKey, forKey: .deviceFileKey)
            try c.encode(sha256, forKey: .sha256)
            try c.encode(at, forKey: .at)
        }
    }
}

/// Append-only, fsynced JSON Lines log of library events.
///
/// Thread-safe: all writes are serialized by an internal lock.
public final class Manifest: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    private static let newline = Data("\n".utf8)

    /// Opens (creating if needed) the manifest at `url`, including its parent directory.
    public init(url: URL) throws {
        self.url = url
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Appends one entry as a single line and fsyncs before returning.
    ///
    /// If the file's last line was torn by a crash (no trailing newline), a newline is
    /// written first so the new entry starts on its own line.
    public func append(_ entry: ManifestEntry) throws {
        var line = try Self.makeEncoder().encode(entry)
        line.append(Self.newline)

        lock.lock()
        defer { lock.unlock() }

        if try lastLineIsTorn() {
            line.insert(contentsOf: Self.newline, at: line.startIndex)
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// True if the file is non-empty and its last byte is not a newline. Caller holds `lock`.
    private func lastLineIsTorn() throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        guard end > 0 else { return false }
        try handle.seek(toOffset: end - 1)
        return try handle.read(upToCount: 1) != Self.newline
    }

    /// Reads all decodable entries. Lines that fail to decode are counted in `skippedLines`.
    /// A missing file yields no entries.
    public static func read(url: URL) throws -> (entries: [ManifestEntry], skippedLines: Int) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], 0) }
        let data = try Data(contentsOf: url)
        let decoder = makeDecoder()
        var entries: [ManifestEntry] = []
        var skipped = 0
        for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            if let entry = try? decoder.decode(ManifestEntry.self, from: Data(line)) {
                entries.append(entry)
            } else {
                skipped += 1
            }
        }
        return (entries, skipped)
    }
}
