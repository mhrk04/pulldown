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
