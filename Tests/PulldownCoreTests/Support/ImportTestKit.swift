import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import PulldownCore

// Shared helpers for import executor tests. Uses only types that already exist in PulldownCore.

/// A real JPEG in memory with EXIF DateTimeOriginal `date` (format `yyyy:MM:dd HH:mm:ss`).
/// `seed` changes the fill colour so different seeds give different bytes (and sha256).
func jpegData(
    date: String = "2024:03:05 10:20:30", model: String = "iPhone 15", seed: Int = 0,
    width: Int = 64, height: Int = 48
) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw FixtureError(description: "CGContext creation failed") }
    let r = CGFloat(seed % 256) / 255
    let g = CGFloat((seed / 256) % 256) / 255
    ctx.setFillColor(red: r, green: g, blue: 0.8, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // A seed-dependent pixel keeps bytes distinct even when colours quantize together.
    ctx.setFillColor(red: 1 - r, green: 1 - g, blue: 0.1, alpha: 1)
    ctx.fill(CGRect(x: seed % width, y: (seed / width) % height, width: 4, height: 4))
    guard let image = ctx.makeImage() else { throw FixtureError(description: "makeImage failed") }

    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
    ) else { throw FixtureError(description: "CGImageDestination creation failed") }
    let props: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date],
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Apple",
            kCGImagePropertyTIFFModel: model,
        ],
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw FixtureError(description: "CGImageDestinationFinalize failed")
    }
    return out as Data
}

/// A real short QuickTime movie, as bytes.
func movData(seconds: Int = 1) async throws -> Data {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("clip.mov")
    try await makeMovie(at: url, seconds: seconds)
    return try Data(contentsOf: url)
}

/// Fast inspector: returns `info` (kind `.video` for .mov/.mp4 files), throws for
/// empty files or files whose bytes start with "BAD".
struct StubInspector: MediaInspecting {
    var info: MediaInfo = MediaInfo(kind: .photo, captureDate: nil, width: 64, height: 48)

    func inspect(_ url: URL) async throws -> MediaInfo {
        let data = try Data(contentsOf: url)
        if data.isEmpty || data.starts(with: Data("BAD".utf8)) { throw MediaError.undecodable }
        var result = info
        if ["mov", "mp4"].contains(url.pathExtension.lowercased()) { result.kind = .video }
        return result
    }
}

/// Collects progress events from a synchronous `@Sendable` callback.
final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [ImportProgress] = []

    func record(_ p: ImportProgress) {
        lock.lock(); defer { lock.unlock() }
        _events.append(p)
    }

    var events: [ImportProgress] {
        lock.lock(); defer { lock.unlock() }
        return _events
    }
}

/// Plenty of free space so the planner never reports a shortage.
let hugeFreeBytes: Int64 = 1 << 50

func planAll(_ source: any PhotoSource, library: Library) async throws -> ImportPlan {
    try await plan(source, library: library, scope: .everything)
}

func planOldest(_ n: Int, _ source: any PhotoSource, library: Library) async throws -> ImportPlan {
    try await plan(source, library: library, scope: .oldest(n))
}

private func plan(_ source: any PhotoSource, library: Library, scope: ImportScope) async throws -> ImportPlan {
    let catalog = try await source.catalog()
    return try ImportPlanner().plan(
        catalog: catalog, deviceID: source.deviceID, deviceName: source.deviceName, scope: scope,
        knownKeys: try library.index.knownDeviceFileKeys(deviceID: source.deviceID),
        freeBytes: hugeFreeBytes, libraryPath: library.root.path,
        skippedKeys: try library.index.skippedKeys(deviceID: source.deviceID))
}

/// A fresh library in a fresh temp directory.
func makeLibrary() throws -> Library {
    try Library.create(inParent: try tempDir())
}

/// Noon local time on the given day, so month folders never straddle a zone boundary.
func localDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

/// Paths of regular files under `dir`, relative to `dir`, sorted.
func regularFiles(under dir: URL) -> [String] {
    let base = dir.resolvingSymlinksInPath().standardizedFileURL.path
    guard let e = FileManager.default.enumerator(
        at: dir, includingPropertiesForKeys: [.isRegularFileKey]
    ) else { return [] }
    var out: [String] = []
    for case let url as URL in e {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        out.append(path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path)
    }
    return out.sorted()
}

/// Index rows for the catalog items of the given device.
func indexRows(_ library: Library, deviceID: String, _ catalog: [CatalogItem]) throws -> [ItemRecord] {
    try library.index.items(
        deviceFileKeys: Set(catalog.map { deviceFileKey(deviceID: deviceID, item: $0) }))
}

func manifestEntries(_ library: Library) throws -> [ManifestEntry] {
    try Manifest.read(url: library.manifestURL).entries
}
