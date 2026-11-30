import Foundation
@testable import PulldownCore

/// In-memory `PhotoSource` with scriptable per-item behaviour, used to test all import/delete rules.
actor FakePhotoSource: PhotoSource {
    enum FakeBehavior: Sendable {
        case ok
        /// Download throws `.notOnDevice` (iCloud-only).
        case fail
        /// Download succeeds but writes an empty file.
        case zeroBytes
        /// Device converts on send: file gets extension `ext` and contents `bytes`.
        case converted(ext: String, bytes: Data)
        /// Writes half the bytes, then the device disconnects and the download throws `.disconnected`.
        case disconnectMidWrite
    }

    struct FakeItem: Sendable {
        var catalog: CatalogItem
        var bytes: Data
        var behavior: FakeBehavior

        init(catalog: CatalogItem, bytes: Data, behavior: FakeBehavior = .ok) {
            self.catalog = catalog
            self.bytes = bytes
            self.behavior = behavior
        }

        /// Convenience: handle defaults to `name`.
        init(
            name: String, size: Int64, created: Date, bytes: Data,
            behavior: FakeBehavior = .ok, livePairKey: String? = nil,
            handle: String? = nil, uti: String = "public.data"
        ) {
            self.catalog = CatalogItem(
                handle: handle ?? name, fileName: name, catalogSize: size,
                creationDate: created, uti: uti, livePairKey: livePairKey
            )
            self.bytes = bytes
            self.behavior = behavior
        }
    }

    nonisolated let deviceID: String
    nonisolated let deviceName: String

    private var items: [FakeItem]
    private var connected = true
    private var downloadCount = 0

    /// When set, downloads after this many successful ones throw `.disconnected` and disconnect the source.
    var disconnectAfterDownloads: Int?
    /// Handles whose deletion reports `.failed`.
    var deleteFailures: Set<String> = []
    private(set) var deletedHandles: [String] = []

    init(deviceID: String, name: String, items: [FakeItem]) {
        self.deviceID = deviceID
        self.deviceName = name
        self.items = items
    }

    func setConnected(_ value: Bool) { connected = value }
    func setItems(_ newItems: [FakeItem]) { items = newItems }
    func set(disconnectAfterDownloads value: Int?) { disconnectAfterDownloads = value }
    func set(deleteFailures value: Set<String>) { deleteFailures = value }

    func catalog() async throws -> [CatalogItem] {
        guard connected else { throw SourceError.disconnected }
        return items.map(\.catalog)
    }

    func download(_ item: CatalogItem, into directory: URL) async throws -> URL {
        guard connected else { throw SourceError.disconnected }
        if let limit = disconnectAfterDownloads, downloadCount >= limit {
            connected = false
            throw SourceError.disconnected
        }
        guard let fake = items.first(where: { $0.catalog.handle == item.handle }) else {
            throw SourceError.other("unknown handle \(item.handle)")
        }
        let target = directory.appendingPathComponent(item.fileName)
        switch fake.behavior {
        case .ok:
            try fake.bytes.write(to: target)
        case .fail:
            throw SourceError.notOnDevice
        case .zeroBytes:
            try Data().write(to: target)
        case let .converted(ext, bytes):
            let converted = target.deletingPathExtension().appendingPathExtension(ext)
            try bytes.write(to: converted)
            downloadCount += 1
            return converted
        case .disconnectMidWrite:
            try fake.bytes.prefix(fake.bytes.count / 2).write(to: target)
            connected = false
            throw SourceError.disconnected
        }
        downloadCount += 1
        return target
    }

    func delete(_ toDelete: [CatalogItem]) async throws -> [String: DeleteOutcome] {
        guard connected else { throw SourceError.disconnected }
        var outcomes: [String: DeleteOutcome] = [:]
        for entry in toDelete {
            if deleteFailures.contains(entry.handle) {
                outcomes[entry.handle] = .failed("simulated delete failure")
            } else if let index = items.firstIndex(where: { $0.catalog.handle == entry.handle }) {
                items.remove(at: index)
                deletedHandles.append(entry.handle)
                outcomes[entry.handle] = .deleted
            } else {
                outcomes[entry.handle] = .failed("not found")
            }
        }
        return outcomes
    }
}
