import Foundation

/// What a sidecar file attached to a catalog item is.
public enum SidecarKind: String, Sendable, Codable {
    /// The video half of a Live Photo (`.MOV`).
    case liveVideo
    /// A Photos edit file (`.AAE`).
    case adjustment
    /// Any other attached file. It is copied too, because deleting the item on the phone
    /// removes it as well.
    case other
}

/// A file the device stores with a catalog item and deletes together with it (for example a
/// Live Photo's video). It is not a catalog item of its own.
public struct SidecarItem: Sendable, Hashable {
    /// Opaque per-connection handle, like `CatalogItem.handle`.
    public let handle: String
    public let fileName: String
    public let catalogSize: Int64
    public let kind: SidecarKind

    public init(handle: String, fileName: String, catalogSize: Int64, kind: SidecarKind) {
        self.handle = handle
        self.fileName = fileName
        self.catalogSize = catalogSize
        self.kind = kind
    }
}

/// One entry in a device's photo catalog, using only values the device reports.
public struct CatalogItem: Sendable, Hashable {
    /// Opaque per-connection handle. Not stable across reconnects; match by `deviceFileKey` instead.
    public let handle: String
    public let fileName: String
    /// Size as reported by the catalog. The downloaded file may differ (e.g. HEIC converted to JPG).
    public let catalogSize: Int64
    public let creationDate: Date
    public let uti: String
    /// Shared key linking two top-level catalog items that must be imported and deleted
    /// together. No current source sets it: a Live Photo's video is a sidecar (`sidecars`).
    public let livePairKey: String?
    /// Files stored with this item (Live Photo video, edit file). They are imported with it,
    /// and deleting the item on the device deletes them too.
    public let sidecars: [SidecarItem]

    public init(
        handle: String, fileName: String, catalogSize: Int64,
        creationDate: Date, uti: String, livePairKey: String?, sidecars: [SidecarItem] = []
    ) {
        self.handle = handle
        self.fileName = fileName
        self.catalogSize = catalogSize
        self.creationDate = creationDate
        self.uti = uti
        self.livePairKey = livePairKey
        self.sidecars = sidecars
    }

    /// Catalog bytes of the item and all its sidecars.
    public var totalSize: Int64 {
        sidecars.reduce(catalogSize) { $0 + $1.catalogSize }
    }

    /// True if one of the sidecars is a Live Photo video.
    public var hasLiveVideo: Bool { sidecars.contains { $0.kind == .liveVideo } }
}

public enum DeleteOutcome: Sendable, Equatable {
    case deleted
    case failed(String)
}

public enum SourceError: Error, Equatable, Sendable {
    /// The item is not stored on the device (iCloud-only).
    case notOnDevice
    case disconnected
    case other(String)
}

/// The only view `PulldownCore` has of a phone.
public protocol PhotoSource: Sendable {
    var deviceID: String { get }
    var deviceName: String { get }
    func catalog() async throws -> [CatalogItem]
    /// Downloads `item` into `directory` and returns the URL of the written file.
    func download(_ item: CatalogItem, into directory: URL) async throws -> URL
    /// Downloads one sidecar of `item` into `directory` and returns the URL of the written file.
    func downloadSidecar(_ sidecar: SidecarItem, of item: CatalogItem, into directory: URL) async throws -> URL
    /// Deletes `items` from the device. Result is keyed by handle.
    func delete(_ items: [CatalogItem]) async throws -> [String: DeleteOutcome]
}

/// Stable identity of a device file, built from catalog values only.
public func deviceFileKey(deviceID: String, item: CatalogItem) -> String {
    let seconds = Int(item.creationDate.timeIntervalSince1970.rounded(.down))
    return "\(deviceID)|\(item.fileName)|\(item.catalogSize)|\(seconds)"
}

/// The keys the sidecars of an item are recorded under, in `sidecars` order:
/// `<still key>|sidecar:<kind>`, and `…:<n>` for the n-th (n ≥ 2) sidecar of the same kind.
/// `stillKey` is the key the item itself is recorded under (see `twinKeys(for:deviceID:)`).
public func sidecarKeys(stillKey: String, sidecars: [SidecarItem]) -> [String] {
    var seen: [SidecarKind: Int] = [:]
    return sidecars.map { sidecar in
        let n = seen[sidecar.kind, default: 0] + 1
        seen[sidecar.kind] = n
        let key = "\(stillKey)|sidecar:\(sidecar.kind.rawValue)"
        return n == 1 ? key : "\(key):\(n)"
    }
}

/// The key each catalog item is recorded under, by handle. An item whose `deviceFileKey` is
/// unique in `catalog` uses it as is. Twins (several items sharing a key) each get
/// `<key>#<handle>`, so a row for one twin never matches another, and the plain key is never
/// written for a twin: once the other twins leave the phone, the survivor can't match a row
/// that belonged to one of them. The planner and the executor both use this.
public func twinKeys(for catalog: [CatalogItem], deviceID: String) -> [String: String] {
    let bases = catalog.map { deviceFileKey(deviceID: deviceID, item: $0) }
    var counts: [String: Int] = [:]
    for base in bases { counts[base, default: 0] += 1 }
    var keys: [String: String] = [:]
    for (item, base) in zip(catalog, bases) {
        keys[item.handle] = (counts[base] ?? 0) > 1 ? "\(base)#\(item.handle)" : base
    }
    return keys
}

/// Plain keys that have, or had, a twin row (`<key>#…`) among `recordedKeys`. Such a key is
/// never trusted for deletion: the row under the plain key may belong to a different twin.
/// Every prefix ending before a `#` counts, which can only add keys (stricter), never miss one.
func twinBaseKeys(in recordedKeys: Set<String>) -> Set<String> {
    var bases: Set<String> = []
    for key in recordedKeys where key.contains("#") {
        var index = key.startIndex
        while let hash = key[index...].firstIndex(of: "#") {
            bases.insert(String(key[..<hash]))
            index = key.index(after: hash)
        }
    }
    return bases
}
