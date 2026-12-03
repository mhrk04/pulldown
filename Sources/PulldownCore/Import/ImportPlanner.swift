import Foundation

/// How much of the new material to import.
public enum ImportScope: Sendable, Equatable {
    case everything
    /// The oldest `n` new items, widened so Live Photo pairs stay together.
    case oldest(Int)
}

public enum SpaceCheck: Sendable, Equatable {
    case ok
    case insufficient(shortBy: Int64)
}

public enum PlanError: Error, Equatable, Sendable {
    case invalidCount
}

/// What an import would do, computed before any file is copied.
public struct ImportPlan: Sendable, Equatable {
    public let deviceID: String
    public let deviceName: String
    /// Catalog items not yet in the library, sorted by (creationDate, fileName).
    public let newItems: [CatalogItem]
    /// Items that were not stored on the iPhone (iCloud-only) at an earlier import and are
    /// still not in the library, sorted like `newItems`. Not counted in `newItems`.
    public let notOnDevice: [CatalogItem]
    /// The items chosen by the scope, in import order: new items first, then (for
    /// `.everything`) the `notOnDevice` items as retries.
    public let selected: [CatalogItem]
    public let alreadyInLibrary: Int
    /// Bytes of the selected items including their sidecars, without the `notOnDevice` retries.
    /// The space check uses this.
    public let selectedBytes: Int64
    public let destinationPath: String
    public let freeBytes: Int64
    public let spaceCheck: SpaceCheck
    /// How many of `selected` are `notOnDevice` retries (only with `.everything`), and their bytes.
    public let retryCount: Int
    public let retryBytes: Int64
    /// The key each catalog item is recorded under, by handle (see `twinKeys(for:deviceID:)`).
    public let recordKeys: [String: String]

    public init(
        deviceID: String, deviceName: String, newItems: [CatalogItem], selected: [CatalogItem],
        alreadyInLibrary: Int, selectedBytes: Int64, destinationPath: String,
        freeBytes: Int64, spaceCheck: SpaceCheck, notOnDevice: [CatalogItem] = [],
        retryCount: Int = 0, retryBytes: Int64 = 0, recordKeys: [String: String] = [:]
    ) {
        self.retryCount = retryCount
        self.retryBytes = retryBytes
        self.recordKeys = recordKeys
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.newItems = newItems
        self.notOnDevice = notOnDevice
        self.selected = selected
        self.alreadyInLibrary = alreadyInLibrary
        self.selectedBytes = selectedBytes
        self.destinationPath = destinationPath
        self.freeBytes = freeBytes
        self.spaceCheck = spaceCheck
    }
}

public struct ImportPlanner: Sendable {
    /// Free space that must remain on the destination after the import.
    public static let spaceMargin: Int64 = 1_000_000_000

    public init() {}

    public func plan(
        catalog: [CatalogItem], deviceID: String, deviceName: String, scope: ImportScope,
        knownKeys: Set<String>, freeBytes: Int64, libraryPath: String,
        skippedKeys: Set<String> = []
    ) throws -> ImportPlan {
        if case .oldest(let n) = scope, n < 1 { throw PlanError.invalidCount }

        let byDateThenName: (CatalogItem, CatalogItem) -> Bool = { a, b in
            a.creationDate != b.creationDate
                ? a.creationDate < b.creationDate
                : a.fileName < b.fileName
        }
        // A twin is known only if its own `<key>#<handle>` has a row.
        let recordKeys = twinKeys(for: catalog, deviceID: deviceID)
        // An item with sidecars is known only if the item and every sidecar have a row.
        let notKnown = catalog.filter { item in
            let key = recordKeys[item.handle] ?? deviceFileKey(deviceID: deviceID, item: item)
            return !knownKeys.contains(key)
                || !sidecarKeys(stillKey: key, sidecars: item.sidecars).allSatisfy(knownKeys.contains)
        }
        let newItems = notKnown
            .filter { !skippedKeys.contains(deviceFileKey(deviceID: deviceID, item: $0)) }
            .sorted(by: byDateThenName)
        let notOnDevice = notKnown
            .filter { skippedKeys.contains(deviceFileKey(deviceID: deviceID, item: $0)) }
            .sorted(by: byDateThenName)

        let firstPass: [CatalogItem]
        let retries: [CatalogItem]
        switch scope {
        case .everything:
            firstPass = newItems
            retries = notOnDevice
        case .oldest(let n):
            firstPass = Self.takeOldest(n, from: newItems)
            retries = []
        }

        // Retries were iCloud-only last time and most likely still are: they don't count
        // toward the space check (the executor also adds them to its totals only when tried).
        // Sizes include sidecars (a Live Photo's video is often larger than its still).
        let selectedBytes = firstPass.reduce(Int64(0)) { $0 + $1.totalSize }
        let retryBytes = retries.reduce(Int64(0)) { $0 + $1.totalSize }
        let short = selectedBytes + Self.spaceMargin - freeBytes
        let spaceCheck: SpaceCheck = short > 0 ? .insufficient(shortBy: short) : .ok

        return ImportPlan(
            deviceID: deviceID, deviceName: deviceName, newItems: newItems, selected: firstPass + retries,
            alreadyInLibrary: catalog.count - notKnown.count, selectedBytes: selectedBytes,
            destinationPath: libraryPath, freeBytes: freeBytes, spaceCheck: spaceCheck,
            notOnDevice: notOnDevice, retryCount: retries.count, retryBytes: retryBytes,
            recordKeys: recordKeys)
    }

    /// Takes items in order until at least `n` are taken, pulling in every new
    /// partner of a Live Photo right after the item that brought it in.
    private static func takeOldest(_ n: Int, from sorted: [CatalogItem]) -> [CatalogItem] {
        var taken: [CatalogItem] = []
        var takenIndices = Set<Int>()
        for (i, item) in sorted.enumerated() {
            if taken.count >= n { break }
            if takenIndices.contains(i) { continue }
            taken.append(item)
            takenIndices.insert(i)
            guard let pair = item.livePairKey else { continue }
            for (j, other) in sorted.enumerated()
            where !takenIndices.contains(j) && other.livePairKey == pair {
                taken.append(other)
                takenIndices.insert(j)
            }
        }
        return taken
    }
}
