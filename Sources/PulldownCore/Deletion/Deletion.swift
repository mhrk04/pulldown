import Foundation

/// A device catalog item paired with the library row that proves it is safely imported.
public struct EligibleItem: Sendable {
    public let catalogItem: CatalogItem
    public let record: ItemRecord

    public init(catalogItem: CatalogItem, record: ItemRecord) {
        self.catalogItem = catalogItem
        self.record = record
    }
}

/// Items that may be deleted from the device, in catalog order.
public struct EligibleSet: Sendable {
    public let items: [EligibleItem]
    /// Sum of `catalogSize` over `items`.
    public let totalBytes: Int64

    public init(items: [EligibleItem]) {
        self.items = items
        self.totalBytes = items.reduce(Int64(0)) { $0 + $1.catalogItem.catalogSize }
    }

    public init(items: [EligibleItem], totalBytes: Int64) {
        self.items = items
        self.totalBytes = totalBytes
    }
}

/// Finds the device items that are in the library and not yet deleted from the device.
public struct DeletionPlanner: Sendable {
    public init() {}

    /// Catalog items whose `device_file_key` has a row with `deletedFromDeviceAt == nil`.
    /// A Live Photo pair is included only if every member is eligible.
    public func eligible(catalog: [CatalogItem], deviceID: String, index: IndexStore) throws -> EligibleSet {
        let keys = catalog.map { deviceFileKey(deviceID: deviceID, item: $0) }
        let rows = try index.items(deviceFileKeys: Set(keys))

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
        for (item, key) in zip(catalog, keys) where rowByKey[key] == nil || blocked.contains(key) {
            if let pair = item.livePairKey { brokenPairs.insert(pair) }
        }

        var items: [EligibleItem] = []
        for (item, key) in zip(catalog, keys) {
            guard !blocked.contains(key), let record = rowByKey[key] else { continue }
            if let pair = item.livePairKey, brokenPairs.contains(pair) { continue }
            items.append(EligibleItem(catalogItem: item, record: record))
        }
        return EligibleSet(items: items)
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
        let fm = FileManager.default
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
            let current = EligibleItem(catalogItem: freshItem, record: item.record)
            let pair = freshItem.livePairKey ?? item.record.livePairKey

            // A stored path or hash that fails validation is never trusted (SEC-3).
            guard LibraryPath.isValidSHA256(item.record.sha256),
                  let url = LibraryPath.url(for: item.record.relativePath, in: library.root)
            else {
                result.mismatched.append(current)
                if let pair { badPairs.insert(pair) }
                continue
            }
            if !fm.fileExists(atPath: url.path) {
                result.missing.append(current)
                if let pair { badPairs.insert(pair) }
                continue
            }
            let hash = try? sha256(of: url)
            if hash != item.record.sha256 {
                result.mismatched.append(current)
                if let pair { badPairs.insert(pair) }
                continue
            }
            ok.append(current)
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
        let at = now()
        do {
            try library.index.markDeleted(itemIDs: deleted.compactMap(\.record.id), at: at)
        } catch {
            result.failed += deleted.map { ($0, "Deleted from iPhone but not recorded in the library: \(error)") }
            return result
        }
        for item in deleted {
            let key = item.record.deviceFileKey
                ?? deviceFileKey(deviceID: source.deviceID, item: item.catalogItem)
            do {
                try library.manifest.append(.deleted(deviceFileKey: key, sha256: item.record.sha256, at: at))
                result.deleted.append(item)
            } catch {
                result.failed.append((item, "Deleted from iPhone but not written to the manifest: \(error)"))
            }
        }
        return result
    }
}
