import CryptoKit
import Foundation

/// Lowercase hex SHA-256 of the file at `url`, streamed in 1 MiB chunks.
public func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    let chunkSize = 1024 * 1024
    while true {
        let chunk = try autoreleasepool { try handle.read(upToCount: chunkSize) }
        guard let chunk, !chunk.isEmpty else { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}
