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

    enum SidecarBehavior: Sendable {
        case ok
        /// The sidecar download throws `.other`.
        case fail
    }

    /// A sidecar file (Live Photo video, edit file) attached to a fake item.
    struct FakeSidecar: Sendable {
        var sidecar: SidecarItem
        var bytes: Data
        var behavior: SidecarBehavior

        /// Handle defaults to `sidecar:<name>`; catalog size equals the byte count.
        init(
            name: String, kind: SidecarKind, bytes: Data, behavior: SidecarBehavior = .ok,
            handle: String? = nil, size: Int64? = nil
        ) {
            self.sidecar = SidecarItem(
                handle: handle ?? "sidecar:\(name)", fileName: name,
                catalogSize: size ?? Int64(bytes.count), kind: kind)
            self.bytes = bytes
            self.behavior = behavior
        }
    }

    struct FakeItem: Sendable {
        var catalog: CatalogItem
        var bytes: Data
        var behavior: FakeBehavior
        var sidecars: [FakeSidecar]

        init(catalog: CatalogItem, bytes: Data, behavior: FakeBehavior = .ok, sidecars: [FakeSidecar] = []) {
            self.catalog = sidecars.isEmpty ? catalog : CatalogItem(
                handle: catalog.handle, fileName: catalog.fileName, catalogSize: catalog.catalogSize,
                creationDate: catalog.creationDate, uti: catalog.uti, livePairKey: catalog.livePairKey,
                sidecars: sidecars.map(\.sidecar))
            self.bytes = bytes
            self.behavior = behavior
            self.sidecars = sidecars
        }

        /// Convenience: handle defaults to `name`.
        init(
            name: String, size: Int64, created: Date, bytes: Data,
            behavior: FakeBehavior = .ok, livePairKey: String? = nil,
            handle: String? = nil, uti: String = "public.data", sidecars: [FakeSidecar] = []
        ) {
            self.catalog = CatalogItem(
                handle: handle ?? name, fileName: name, catalogSize: size,
                creationDate: created, uti: uti, livePairKey: livePairKey,
                sidecars: sidecars.map(\.sidecar)
            )
            self.bytes = bytes
            self.behavior = behavior
            self.sidecars = sidecars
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
    /// Sidecar handles in the order they were downloaded.
    private(set) var sidecarDownloads: [String] = []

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

    func downloadSidecar(_ sidecar: SidecarItem, of item: CatalogItem, into directory: URL) async throws -> URL {
        guard connected else { throw SourceError.disconnected }
        guard let fake = items.first(where: { $0.catalog.handle == item.handle }),
              let side = fake.sidecars.first(where: { $0.sidecar.handle == sidecar.handle })
        else { throw SourceError.other("unknown sidecar handle \(sidecar.handle)") }
        sidecarDownloads.append(sidecar.handle)
        switch side.behavior {
        case .ok:
            let target = directory.appendingPathComponent(sidecar.fileName)
            try side.bytes.write(to: target)
            return target
        case .fail:
            throw SourceError.other("simulated sidecar download failure")
        }
    }

    func delete(_ toDelete: [CatalogItem]) async throws -> [String: DeleteOutcome] {
        guard connected else { throw SourceError.disconnected }
        var outcomes: [String: DeleteOutcome] = [:]
        for entry in toDelete {
            if deleteFailures.contains(entry.handle) {
                outcomes[entry.handle] = .failed("simulated delete failure")
            } else if let index = items.firstIndex(where: { $0.catalog.handle == entry.handle }) {
                // Like the phone, deleting an item removes its sidecars with it.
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
