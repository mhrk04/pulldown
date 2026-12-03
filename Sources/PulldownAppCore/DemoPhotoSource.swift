import CoreGraphics
import Foundation
import ImageIO
import PulldownCore
import UniformTypeIdentifiers

/// A fake iPhone for the hidden `--fake-device <n>` flag. Generates `count` small JPEGs on the
/// fly, each a different colour, with EXIF dates spread over the last two years (oldest first).
/// After `disconnectAfter` successful downloads it behaves like an unplugged phone.
/// `delayMillis` slows each download, so a running import can be observed.
public actor DemoPhotoSource: PhotoSource {
    public nonisolated let deviceID: String
    public nonisolated let deviceName: String

    private struct Entry {
        let item: CatalogItem
        let bytes: Data
        /// Bytes of each sidecar, by sidecar handle.
        let sidecarBytes: [String: Data]
    }

    private let count: Int
    private let adjustmentEvery: Int?
    private let disconnectAfter: Int?
    private let delayMillis: Int
    private let anchor: Date
    private var entries: [Entry]?
    private var deleted: Set<String> = []
    private var downloads = 0
    private var connected = true

    /// `adjustmentEvery`: every n-th item gets an `.AAE` edit sidecar (none when nil).
    public init(
        count: Int, disconnectAfter: Int? = nil, delayMillis: Int = 0,
        deviceID: String = "demo-device", name: String = "Demo iPhone", now: Date = Date(),
        adjustmentEvery: Int? = nil
    ) {
        self.count = max(count, 0)
        self.adjustmentEvery = adjustmentEvery.flatMap { $0 > 0 ? $0 : nil }
        self.disconnectAfter = disconnectAfter
        self.delayMillis = max(delayMillis, 0)
        self.deviceID = deviceID
        self.deviceName = name
        self.anchor = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
    }

    public func catalog() async throws -> [CatalogItem] {
        guard connected else { throw SourceError.disconnected }
        return try allEntries().filter { !deleted.contains($0.item.handle) }.map(\.item)
    }

    public func download(_ item: CatalogItem, into directory: URL) async throws -> URL {
        guard connected else { throw SourceError.disconnected }
        if let limit = disconnectAfter, downloads >= limit {
            connected = false
            throw SourceError.disconnected
        }
        guard !deleted.contains(item.handle),
              let entry = try allEntries().first(where: { $0.item.handle == item.handle })
        else { throw SourceError.other("unknown handle \(item.handle)") }
        if delayMillis > 0 { try? await Task.sleep(for: .milliseconds(delayMillis)) }
        let target = directory.appendingPathComponent(item.fileName)
        try entry.bytes.write(to: target)
        downloads += 1
        return target
    }

    public func downloadSidecar(
        _ sidecar: SidecarItem, of item: CatalogItem, into directory: URL
    ) async throws -> URL {
        guard connected else { throw SourceError.disconnected }
        guard !deleted.contains(item.handle),
              let entry = try allEntries().first(where: { $0.item.handle == item.handle }),
              let bytes = entry.sidecarBytes[sidecar.handle]
        else { throw SourceError.other("unknown sidecar handle \(sidecar.handle)") }
        let target = directory.appendingPathComponent(sidecar.fileName)
        try bytes.write(to: target)
        return target
    }

    public func delete(_ items: [CatalogItem]) async throws -> [String: DeleteOutcome] {
        guard connected else { throw SourceError.disconnected }
        let known = Set(try allEntries().map(\.item.handle))
        var outcomes: [String: DeleteOutcome] = [:]
        for item in items {
            if known.contains(item.handle), !deleted.contains(item.handle) {
                deleted.insert(item.handle)
                outcomes[item.handle] = .deleted
            } else {
                outcomes[item.handle] = .failed("not found")
            }
        }
        return outcomes
    }

    private func allEntries() throws -> [Entry] {
        if let entries { return entries }
        let span: TimeInterval = 2 * 365 * 86_400
        let built = try (0..<count).map { i -> Entry in
            let fraction = count > 1 ? Double(count - 1 - i) / Double(count - 1) : 0
            let date = anchor.addingTimeInterval(-(span * fraction).rounded(.down))
            let bytes = try Self.jpeg(index: i, date: date)
            let name = String(format: "IMG_%04d.JPG", i + 1)
            var sidecars: [SidecarItem] = []
            var sidecarBytes: [String: Data] = [:]
            if let every = adjustmentEvery, (i + 1) % every == 0 {
                let edit = Data("<?xml version=\"1.0\"?><plist><dict><key>demo</key><integer>\(i)</integer></dict></plist>".utf8)
                let sidecar = SidecarItem(
                    handle: "demo:\(i)/aae", fileName: String(format: "IMG_%04d.AAE", i + 1),
                    catalogSize: Int64(edit.count), kind: .adjustment)
                sidecars.append(sidecar)
                sidecarBytes[sidecar.handle] = edit
            }
            let item = CatalogItem(
                handle: "demo:\(i)", fileName: name, catalogSize: Int64(bytes.count),
                creationDate: date, uti: UTType.jpeg.identifier, livePairKey: nil, sidecars: sidecars)
            return Entry(item: item, bytes: bytes, sidecarBytes: sidecarBytes)
        }
        entries = built
        return built
    }

    private static let exifFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    private static func jpeg(index: Int, date: Date) throws -> Data {
        let width = 64, height = 48
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw SourceError.other("CGContext creation failed") }
        let hue = CGFloat((index * 47) % 360) / 360
        ctx.setFillColor(red: hue, green: 1 - hue, blue: CGFloat((index * 13) % 100) / 100, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { throw SourceError.other("makeImage failed") }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw SourceError.other("CGImageDestination creation failed") }
        let stamp = exifFormatter.string(from: date)
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: stamp,
                kCGImagePropertyExifDateTimeDigitized: stamp,
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Pulldown",
                kCGImagePropertyTIFFModel: "Demo iPhone",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw SourceError.other("CGImageDestinationFinalize failed")
        }
        return out as Data
    }
}
