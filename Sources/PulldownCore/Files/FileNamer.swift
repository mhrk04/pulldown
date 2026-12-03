import Foundation

/// Where an incoming file should land inside a month folder.
public enum Destination: Equatable, Sendable {
    /// No file exists at this URL yet; move the incoming file here.
    case new(URL)
    /// A file with identical bytes already exists here; reuse it.
    case existingIdentical(URL)
}

public enum FileNamer {
    static let maxBytes = 200

    /// Turns a device-supplied filename into one safe path component.
    ///
    /// NFC-normalizes, maps `/`, `:`, `\` and control characters to `_`,
    /// prefixes a leading dot with `_` (so `../x` becomes `_.._x`), keeps the
    /// extension, caps the result at 200 UTF-8 bytes, and turns empty into `unnamed`.
    public static func sanitize(_ name: String) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for scalar in normalized.unicodeScalars {
            if scalar == "/" || scalar == ":" || scalar == "\\"
                || scalar.properties.generalCategory == .control {
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var result = String(scalars)
        if result.isEmpty { return "unnamed" }
        if result.hasPrefix(".") { result = "_" + result }
        return truncate(result)
    }

    /// `"YYYY/YYYY-MM"` for `date` in `calendar`.
    public static func folder(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        let year = String(format: "%04d", c.year ?? 0)
        let month = String(format: "%02d", c.month ?? 0)
        return "\(year)/\(year)-\(month)"
    }

    /// Probes `name.ext`, `name-1.ext`, `name-2.ext`, … in `folder`.
    /// The first free path is `.new`. An occupied path whose hash equals `sha256`
    /// is `.existingIdentical`. Any other occupied path moves on to the next suffix.
    public static func resolveDestination(
        fileName: String,
        folder: URL,
        sha256: String,
        hashOf: (URL) throws -> String
    ) throws -> Destination {
        let safe = sanitize(fileName)
        let (base, ext) = split(safe)
        let fm = FileManager.default
        var n = 0
        while true {
            let candidate = n == 0 ? safe : truncate(joined(base: "\(base)-\(n)", ext: ext))
            let url = folder.appendingPathComponent(candidate, isDirectory: false)
            if !fm.fileExists(atPath: url.path) { return .new(url) }
            if try hashOf(url) == sha256 { return .existingIdentical(url) }
            n += 1
        }
    }

    /// Like `resolveDestination`, for files that must share one base name (a still and its
    /// sidecars): probes `base.<ext>…`, then `base-1.<ext>…`, and so on, and takes the first
    /// suffix at which every part is free or already holds identical bytes. `base` should come
    /// from a sanitized name. Returns one destination per part, in order.
    public static func resolveGroupDestination(
        base: String,
        parts: [(ext: String?, sha256: String)],
        folder: URL,
        hashOf: (URL) throws -> String
    ) throws -> [Destination] {
        let fm = FileManager.default
        var n = 0
        while true {
            let candidate = n == 0 ? base : "\(base)-\(n)"
            var result: [Destination] = []
            for part in parts {
                let url = folder.appendingPathComponent(
                    truncate(joined(base: candidate, ext: part.ext)), isDirectory: false)
                if !fm.fileExists(atPath: url.path) {
                    result.append(.new(url))
                } else if try hashOf(url) == part.sha256 {
                    result.append(.existingIdentical(url))
                } else {
                    break
                }
            }
            if result.count == parts.count { return result }
            n += 1
        }
    }

    // MARK: - Helpers

    /// Splits off the last extension. A name with no dot past the first character has none.
    static func split(_ name: String) -> (base: String, ext: String?) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, nil) }
        let ext = String(name[name.index(after: dot)...])
        if ext.isEmpty { return (name, nil) }
        return (String(name[..<dot]), ext)
    }

    static func joined(base: String, ext: String?) -> String {
        ext.map { "\(base).\($0)" } ?? base
    }

    /// Trims the base name on a Character boundary until the whole name fits `maxBytes`.
    static func truncate(_ name: String) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let (base, ext) = split(name)
        let suffixBytes = ext.map { $0.utf8.count + 1 } ?? 0
        if suffixBytes >= maxBytes {
            return trimmed(name, toBytes: maxBytes)
        }
        let trimmedBase = trimmed(base, toBytes: maxBytes - suffixBytes)
        return joined(base: trimmedBase.isEmpty ? "unnamed" : trimmedBase, ext: ext)
    }

    private static func trimmed(_ s: String, toBytes limit: Int) -> String {
        var out = ""
        var bytes = 0
        for ch in s {
            let n = String(ch).utf8.count
            if bytes + n > limit { break }
            out.append(ch)
            bytes += n
        }
        return out
    }
}
