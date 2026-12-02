import Foundation

/// Validation for paths and hashes read from `index.sqlite` or `manifest.jsonl`, which a
/// crafted library could fill with values that escape the library folder.
public enum LibraryPath {
    /// The file URL for a stored `relativePath`, or nil unless it is `Originals/…` with no
    /// `..`, `.`, or empty components, no NUL, and resolves under `root`.
    public static func url(for relativePath: String, in root: URL) -> URL? {
        guard isSafeRelativePath(relativePath) else { return nil }
        // With no "..", "." or empty components the joined path cannot leave `root`, so no
        // per-row standardization is needed (BrowserQuery calls this for every row).
        // isDirectory avoids a filesystem check.
        return root.appendingPathComponent(relativePath, isDirectory: false)
    }

    /// One UTF-8 pass: "Originals/" prefix, at least one more component, none of them
    /// empty, "." or "..", and no NUL.
    static func isSafeRelativePath(_ path: String) -> Bool {
        var path = path
        return path.withUTF8 { isSafe($0) }
    }

    private static let originalsPrefix = Array("Originals/".utf8)

    private static func isSafe(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let prefix = originalsPrefix
        guard bytes.count > prefix.count, bytes.starts(with: prefix) else { return false }
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        var start = prefix.count
        var i = start
        while i <= bytes.count {
            if i == bytes.count || bytes[i] == slash {
                let len = i - start
                if len == 0 { return false }
                if bytes[start] == dot && (len == 1 || (len == 2 && bytes[start + 1] == dot)) { return false }
                start = i + 1
            } else if bytes[i] == 0 {
                return false
            }
            i += 1
        }
        return true
    }

    /// True for exactly 64 lowercase hex characters.
    public static func isValidSHA256(_ s: String) -> Bool {
        let utf8 = s.utf8
        return utf8.count == 64 && utf8.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
                || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }
}
