import CoreGraphics
import Foundation
import ImageIO
import PulldownCore
import UniformTypeIdentifiers

struct TestSupportError: Error, CustomStringConvertible {
    let description: String
}

/// Minimal in-memory `PhotoSource` for AppModel tests.
/// - `failNames`: downloads of these file names throw `.notOnDevice` (iCloud-only).
/// - `disconnectAfter`: after this many successful downloads the source disconnects.
actor TestPhotoSource: PhotoSource {
    struct Item: Sendable {
        let name: String
        let bytes: Data
        let created: Date
    }

    nonisolated let deviceID: String
    nonisolated let deviceName: String

    private var items: [Item]
    private let failNames: Set<String>
    private let disconnectAfter: Int?
    private var downloads = 0
    private var connected = true

    init(
        deviceID: String = "test-device", name: String = "Test iPhone",
        items: [(name: String, bytes: Data, created: Date)],
        failNames: Set<String> = [], disconnectAfter: Int? = nil
    ) {
        self.deviceID = deviceID
        self.deviceName = name
        self.items = items.map { Item(name: $0.name, bytes: $0.bytes, created: $0.created) }
        self.failNames = failNames
        self.disconnectAfter = disconnectAfter
    }

    private func catalogItem(_ item: Item) -> CatalogItem {
        CatalogItem(
            handle: item.name, fileName: item.name, catalogSize: Int64(item.bytes.count),
            creationDate: item.created, uti: UTType.jpeg.identifier, livePairKey: nil)
    }

    func catalog() async throws -> [CatalogItem] {
        guard connected else { throw SourceError.disconnected }
        return items.map(catalogItem)
    }

    func download(_ item: CatalogItem, into directory: URL) async throws -> URL {
        guard connected else { throw SourceError.disconnected }
        if let limit = disconnectAfter, downloads >= limit {
            connected = false
            throw SourceError.disconnected
        }
        if failNames.contains(item.fileName) { throw SourceError.notOnDevice }
        guard let match = items.first(where: { $0.name == item.handle }) else {
            throw SourceError.other("unknown handle \(item.handle)")
        }
        let target = directory.appendingPathComponent(item.fileName)
        try match.bytes.write(to: target)
        downloads += 1
        return target
    }

    /// Items here have no sidecars.
    func downloadSidecar(_ sidecar: SidecarItem, of item: CatalogItem, into directory: URL) async throws -> URL {
        throw SourceError.other("TestPhotoSource items have no sidecars")
    }

    func delete(_ toDelete: [CatalogItem]) async throws -> [String: DeleteOutcome] {
        guard connected else { throw SourceError.disconnected }
        var outcomes: [String: DeleteOutcome] = [:]
        for entry in toDelete {
            if let index = items.firstIndex(where: { $0.name == entry.handle }) {
                items.remove(at: index)
                outcomes[entry.handle] = .deleted
            } else {
                outcomes[entry.handle] = .failed("not found")
            }
        }
        return outcomes
    }
}

/// A real JPEG; `seed` varies the pixels so each item has distinct bytes.
func testJPEG(seed: Int, width: Int = 32, height: Int = 24) throws -> Data {
    guard let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw TestSupportError(description: "CGContext creation failed") }
    let r = CGFloat(seed % 256) / 255
    ctx.setFillColor(red: r, green: 0.4, blue: 0.7, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 1 - r, green: 0.9, blue: 0.1, alpha: 1)
    ctx.fill(CGRect(x: seed % width, y: (seed / width) % height, width: 3, height: 3))
    guard let image = ctx.makeImage() else { throw TestSupportError(description: "makeImage failed") }

    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
    ) else { throw TestSupportError(description: "CGImageDestination creation failed") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw TestSupportError(description: "CGImageDestinationFinalize failed")
    }
    return out as Data
}

/// `count` items named IMG_0001.JPG… with distinct bytes, one day apart (oldest first).
func testItems(count: Int, prefix: String = "IMG_", startSeed: Int = 1) throws -> [(name: String, bytes: Data, created: Date)] {
    let base = Calendar.current.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 12))!
    return try (0..<count).map { i in
        let n = startSeed + i
        return (
            name: String(format: "\(prefix)%04d.JPG", n),
            bytes: try testJPEG(seed: n * 37),
            created: base.addingTimeInterval(Double(i) * 86_400))
    }
}

/// A fresh, unique temporary directory.
func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-appcore-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Isolated UserDefaults per test.
func makeDefaults() -> UserDefaults {
    let suite = "pulldown-appcore-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

/// Reports a fixed amount of free space.
struct FixedVolumeSpace: VolumeSpace {
    let bytes: Int64
    func availableBytes(at url: URL) throws -> Int64 { bytes }
}

let plentyOfSpace = FixedVolumeSpace(bytes: 1 << 50)
