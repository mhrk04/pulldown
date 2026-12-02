import Foundation

/// One entry in a device's photo catalog, using only values the device reports.
public struct CatalogItem: Sendable, Hashable {
    /// Opaque per-connection handle. Not stable across reconnects; match by `deviceFileKey` instead.
    public let handle: String
    public let fileName: String
    /// Size as reported by the catalog. The downloaded file may differ (e.g. HEIC converted to JPG).
    public let catalogSize: Int64
    public let creationDate: Date
    public let uti: String
    /// Shared key linking a Live Photo's still and its paired video, if any.
    public let livePairKey: String?

    public init(
        handle: String, fileName: String, catalogSize: Int64,
        creationDate: Date, uti: String, livePairKey: String?
    ) {
        self.handle = handle
        self.fileName = fileName
        self.catalogSize = catalogSize
        self.creationDate = creationDate
        self.uti = uti
        self.livePairKey = livePairKey
    }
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
    /// Deletes `items` from the device. Result is keyed by handle.
    func delete(_ items: [CatalogItem]) async throws -> [String: DeleteOutcome]
}

/// Stable identity of a device file, built from catalog values only.
public func deviceFileKey(deviceID: String, item: CatalogItem) -> String {
    let seconds = Int(item.creationDate.timeIntervalSince1970.rounded(.down))
    return "\(deviceID)|\(item.fileName)|\(item.catalogSize)|\(seconds)"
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
