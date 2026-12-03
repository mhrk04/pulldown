import Foundation

/// A device catalog item paired with the library row that proves it is safely imported.
public struct EligibleItem: Sendable {
    public let catalogItem: CatalogItem
    public let record: ItemRecord
    /// The rows of the item's sidecars, in `catalogItem.sidecars` order.
    public let sidecarRecords: [ItemRecord]

    public init(catalogItem: CatalogItem, record: ItemRecord, sidecarRecords: [ItemRecord] = []) {
        self.catalogItem = catalogItem
        self.record = record
        self.sidecarRecords = sidecarRecords
    }
}

/// Items that may be deleted from the device, in catalog order.
public struct EligibleSet: Sendable {
    public let items: [EligibleItem]
    /// Sum of `totalSize` (item plus sidecars) over `items`.
    public let totalBytes: Int64

    public init(items: [EligibleItem]) {
        self.items = items
        self.totalBytes = items.reduce(Int64(0)) { $0 + $1.catalogItem.totalSize }
    }

    public init(items: [EligibleItem], totalBytes: Int64) {
        self.items = items
        self.totalBytes = totalBytes
    }
}

/// Finds the device items that are in the library and not yet deleted from the device.
public struct DeletionPlanner: Sendable {
    public init() {}

    /// Catalog items whose `device_file_key` has a row with `deletedFromDeviceAt == nil`, and
    /// whose sidecars each have such a row too (see `sidecarRows`): deleting an item on the
    /// phone deletes its sidecars. A pair of items sharing a `livePairKey` is included only if
    /// every member is eligible.
    public func eligible(catalog: [CatalogItem], deviceID: String, index: IndexStore) throws -> EligibleSet {
        let keys = catalog.map { deviceFileKey(deviceID: deviceID, item: $0) }
        let partKeys = zip(catalog, keys).flatMap { sidecarKeys(stillKey: $1, sidecars: $0.sidecars) }
        let rows = try index.items(deviceFileKeys: Set(keys + partKeys))

        var rowByKey: [String: ItemRecord] = [:]
        for row in rows where row.deletedFromDeviceAt == nil {
            guard let key = row.deviceFileKey, rowByKey[key] == nil else { continue }
            rowByKey[key] = row
        }

        // A key shared by several catalog items can't tell which one was imported (FM1). A key
        // that has a twin row (`<key>#…`) stays blocked after the twins are gone: the row under
        // the plain key may belong to a twin that is no longer on the phone.
        let blocked = Self.duplicates(keys)
            .union(twinBaseKeys(in: try index.knownDeviceFileKeys(deviceID: deviceID)))

        var brokenPairs: Set<String> = []
        for (item, key) in zip(catalog, keys)
        where rowByKey[key] == nil || blocked.contains(key)
            || Self.sidecarRows(for: item, stillKey: key, rowByKey: rowByKey) == nil {
            if let pair = item.livePairKey { brokenPairs.insert(pair) }
        }

        var items: [EligibleItem] = []
        for (item, key) in zip(catalog, keys) {
            guard !blocked.contains(key), let record = rowByKey[key],
                  let parts = Self.sidecarRows(for: item, stillKey: key, rowByKey: rowByKey)
            else { continue }
            if let pair = item.livePairKey, brokenPairs.contains(pair) { continue }
            items.append(EligibleItem(catalogItem: item, record: record, sidecarRecords: parts))
        }
        return EligibleSet(items: items)
    }

    /// The rows recording `item`'s sidecars, in order, or nil if one is missing. An edit file
    /// (or other non-video sidecar) whose size on the device differs from the stored file was
    /// changed on the phone since the import, so it counts as missing. `rowByKey` holds rows
    /// not yet deleted from the device.
    static func sidecarRows(
        for item: CatalogItem, stillKey: String, rowByKey: [String: ItemRecord]
    ) -> [ItemRecord]? {
        var rows: [ItemRecord] = []
        for (sidecar, key) in zip(item.sidecars, sidecarKeys(stillKey: stillKey, sidecars: item.sidecars)) {
            guard let row = rowByKey[key] else { return nil }
            if sidecar.kind != .liveVideo, row.sizeBytes != sidecar.catalogSize { return nil }
            rows.append(row)
        }
        return rows
    }

    /// Keys that occur more than once.
    static func duplicates(_ keys: [String]) -> Set<String> {
        var seen: Set<String> = []
        var dups: Set<String> = []
        for key in keys where !seen.insert(key).inserted { dups.insert(key) }
        return dups
    }
}

/// The "Free Up Space" confirmation dialog. Its `confirm` is the only way to get a
/// `ConfirmedDeletion`, so the executor cannot run without the user confirming.
public struct DeletionConfirmation: Sendable {
    public let count: Int
    public let bytes: Int64

    public init(count: Int, bytes: Int64) {
        self.count = count
        self.bytes = bytes
    }

    public init(set: EligibleSet) {
        self.init(count: set.items.count, bytes: set.totalBytes)
    }

    public var title: String { "Free Up Space" }

    public var message: String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "Delete \(itemCountText(count)) (\(size)) from this iPhone? If iCloud Photos is on, they will also be deleted from iCloud and your other devices. They stay in Recently Deleted on the iPhone for 30 days before the space is freed."
    }

    public func confirm(_ set: EligibleSet) -> ConfirmedDeletion {
        ConfirmedDeletion(set: set)
    }
}

/// Proof that the user confirmed deleting `set`. Only `DeletionConfirmation.confirm` creates one.
public struct ConfirmedDeletion: Sendable {
    public let set: EligibleSet

    fileprivate init(set: EligibleSet) {
        self.set = set
    }
}

public struct DeletionResult: Sendable {
    public var deleted: [EligibleItem]
    /// The library file's sha256 no longer matches the index (or could not be read).
    public var mismatched: [EligibleItem]
    /// The library file is gone.
    public var missing: [EligibleItem]
    public var failed: [(EligibleItem, String)]

    public init(
        deleted: [EligibleItem] = [], mismatched: [EligibleItem] = [],
        missing: [EligibleItem] = [], failed: [(EligibleItem, String)] = []
    ) {
        self.deleted = deleted
        self.mismatched = mismatched
        self.missing = missing
        self.failed = failed
    }
}

/// Re-verifies confirmed items against the library and a fresh device catalog, then deletes
/// them from the device and records the deletion.
public struct DeletionExecutor: Sendable {
    static let pairFailedReason = "Live Photo pair partner failed verification or is no longer on the iPhone"
    static let duplicateReason = "Duplicate item on iPhone; not deleted for safety"
    static let sidecarMissingReason =
        "Its Live Photo video or edit file is not in the library (or changed on the iPhone); not deleted"

    public init() {}

    public func run(
        _ c: ConfirmedDeletion, source: any PhotoSource, library: Library, now: @Sendable () -> Date
    ) async -> DeletionResult {
        var result = DeletionResult()
        let confirmed = c.set.items
        guard !confirmed.isEmpty else { return result }

        // 1. Fresh catalog: handles from the plan may be stale after a reconnect.
        let fresh: [CatalogItem]
        do {
            fresh = try await source.catalog()
        } catch {
            result.failed = confirmed.map { ($0, "Could not read the iPhone's library: \(error)") }
            return result
        }
        let freshKeys = fresh.map { deviceFileKey(deviceID: source.deviceID, item: $0) }
        // Twins on the phone now, or a twin row in the library, block the key (see the planner).
        let duplicateKeys: Set<String>
        do {
            duplicateKeys = DeletionPlanner.duplicates(freshKeys).union(
                twinBaseKeys(in: try library.index.knownDeviceFileKeys(deviceID: source.deviceID)))
        } catch {
            result.failed = confirmed.map { ($0, "Could not read the library index: \(error)") }
            return result
        }
        var freshByKey: [String: CatalogItem] = [:]
        for (item, key) in zip(fresh, freshKeys) where freshByKey[key] == nil {
            freshByKey[key] = item
        }

        // 2–3. Keep items still on the device, then re-hash their library files.
        var ok: [EligibleItem] = []
        var badPairs: Set<String> = []
        for item in confirmed {
            let baseKey = deviceFileKey(deviceID: source.deviceID, item: item.catalogItem)
            let key = item.record.deviceFileKey ?? baseKey
            if key != baseKey {
                // A twin row (`<key>#<handle>`): which phone item it belongs to can't be proven.
                result.failed.append((item, Self.duplicateReason))
                if let pair = item.catalogItem.livePairKey ?? item.record.livePairKey { badPairs.insert(pair) }
                continue
            }
            guard let freshItem = freshByKey[key] else {
                // Gone from the device: nothing to delete, but its Live partner must stay.
                if let pair = item.catalogItem.livePairKey ?? item.record.livePairKey { badPairs.insert(pair) }
                continue
            }
            if duplicateKeys.contains(key) {
                result.failed.append((item, Self.duplicateReason))
                if let pair = freshItem.livePairKey ?? item.record.livePairKey { badPairs.insert(pair) }
                continue
            }
            let pair = freshItem.livePairKey ?? item.record.livePairKey

            // Deleting the item deletes the sidecars the phone lists for it now, so each of
            // those must be in the library (read fresh: one may have appeared since the plan).
            let sidecarRecords: [ItemRecord]
            do {
                let partKeys = sidecarKeys(stillKey: key, sidecars: freshItem.sidecars)
                var rowByKey: [String: ItemRecord] = [:]
                for row in try library.index.items(deviceFileKeys: Set(partKeys))
                where row.deletedFromDeviceAt == nil {
                    if let k = row.deviceFileKey, rowByKey[k] == nil { rowByKey[k] = row }
                }
                guard let rows = DeletionPlanner.sidecarRows(for: freshItem, stillKey: key, rowByKey: rowByKey)
                else {
                    result.failed.append((item, Self.sidecarMissingReason))
                    if let pair { badPairs.insert(pair) }
                    continue
                }
                sidecarRecords = rows
            } catch {
                result.failed.append((item, "Could not read the library index: \(error)"))
                if let pair { badPairs.insert(pair) }
                continue
            }
            let current = EligibleItem(catalogItem: freshItem, record: item.record, sidecarRecords: sidecarRecords)

            // Re-hash the item's file and every sidecar file.
            switch Self.verify([item.record] + sidecarRecords, in: library) {
            case .ok:
                ok.append(current)
            case .missing:
                result.missing.append(current)
                if let pair { badPairs.insert(pair) }
            case .mismatched:
                result.mismatched.append(current)
                if let pair { badPairs.insert(pair) }
            }
        }

        // 4. A Live Photo pair is deleted whole or not at all.
        var toDelete: [EligibleItem] = []
        for item in ok {
            if let pair = item.catalogItem.livePairKey ?? item.record.livePairKey, badPairs.contains(pair) {
                result.failed.append((item, Self.pairFailedReason))
            } else {
                toDelete.append(item)
            }
        }
        guard !toDelete.isEmpty else { return result }

        // 5–6. Delete with fresh handles.
        let outcomes: [String: DeleteOutcome]
        do {
            outcomes = try await source.delete(toDelete.map(\.catalogItem))
        } catch {
            result.failed += toDelete.map { ($0, "Delete failed: \(error)") }
            return result
        }
        var deleted: [EligibleItem] = []
        for item in toDelete {
            switch outcomes[item.catalogItem.handle] {
            case .deleted?:
                deleted.append(item)
            case .failed(let reason)?:
                result.failed.append((item, reason))
            case nil:
                result.failed.append((item, "The iPhone did not report a result"))
            }
        }

        // 7. Record the deletion in the index and the manifest.
        // The phone deleted each item's sidecars with it: record those rows too.
        let at = now()
        do {
            let ids = deleted.flatMap { ([$0.record] + $0.sidecarRecords).compactMap(\.id) }
            try library.index.markDeleted(itemIDs: ids, at: at)
        } catch {
            result.failed += deleted.map { ($0, "Deleted from iPhone but not recorded in the library: \(error)") }
            return result
        }
        for item in deleted {
            let key = item.record.deviceFileKey
                ?? deviceFileKey(deviceID: source.deviceID, item: item.catalogItem)
            do {
                try library.manifest.append(.deleted(deviceFileKey: key, sha256: item.record.sha256, at: at))
                for row in item.sidecarRecords {
                    guard let rowKey = row.deviceFileKey else { continue }
                    try library.manifest.append(.deleted(deviceFileKey: rowKey, sha256: row.sha256, at: at))
                }
                result.deleted.append(item)
            } catch {
                result.failed.append((item, "Deleted from iPhone but not written to the manifest: \(error)"))
            }
        }
        return result
    }

    private enum Verification { case ok, missing, mismatched }

    /// Re-hashes each row's library file. A stored path or hash that fails validation is never
    /// trusted (SEC-3) and counts as mismatched.
    private static func verify(_ rows: [ItemRecord], in library: Library) -> Verification {
        let fm = FileManager.default
        for row in rows {
            guard LibraryPath.isValidSHA256(row.sha256),
                  let url = LibraryPath.url(for: row.relativePath, in: library.root)
            else { return .mismatched }
            if !fm.fileExists(atPath: url.path) { return .missing }
            if (try? sha256(of: url)) != row.sha256 { return .mismatched }
        }
        return .ok
    }
}
