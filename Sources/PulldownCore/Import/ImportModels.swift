import Foundation

/// A snapshot of a running import, emitted after each processed item.
public struct ImportProgress: Sendable, Equatable {
    /// Items processed so far, including skipped and failed ones.
    public var completedItems: Int
    public var totalItems: Int
    /// Catalog bytes of the processed items.
    public var completedBytes: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var estimatedSecondsRemaining: Double?

    public init(
        completedItems: Int, totalItems: Int, completedBytes: Int64, totalBytes: Int64,
        bytesPerSecond: Double, estimatedSecondsRemaining: Double?
    ) {
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.estimatedSecondsRemaining = estimatedSecondsRemaining
    }
}

/// The outcome of one `ImportExecutor.run`.
public struct ImportSessionResult: Sendable {
    /// The final session as written to the index and manifest.
    public let session: SessionRecord
    /// Items that are not stored on the iPhone (iCloud-only).
    public let notOnDevice: [CatalogItem]
    /// Items that downloaded but could not be verified.
    public let failed: [(item: CatalogItem, reason: String)]
    /// Files written (or reused) in Originals. Content-dedup matches are not counted.
    public var copied: Int { session.copied }

    public init(
        session: SessionRecord, notOnDevice: [CatalogItem], failed: [(item: CatalogItem, reason: String)]
    ) {
        self.session = session
        self.notOnDevice = notOnDevice
        self.failed = failed
    }
}
