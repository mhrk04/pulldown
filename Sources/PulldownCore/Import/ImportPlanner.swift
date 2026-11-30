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
    /// The subset of `newItems` chosen by the scope, in import order.
    public let selected: [CatalogItem]
    public let alreadyInLibrary: Int
    public let selectedBytes: Int64
    public let destinationPath: String
    public let freeBytes: Int64
    public let spaceCheck: SpaceCheck

    public init(
        deviceID: String, deviceName: String, newItems: [CatalogItem], selected: [CatalogItem],
        alreadyInLibrary: Int, selectedBytes: Int64, destinationPath: String,
        freeBytes: Int64, spaceCheck: SpaceCheck
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.newItems = newItems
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
        knownKeys: Set<String>, freeBytes: Int64, libraryPath: String
    ) throws -> ImportPlan {
        if case .oldest(let n) = scope, n < 1 { throw PlanError.invalidCount }

        let newItems = catalog
            .filter { !knownKeys.contains(deviceFileKey(deviceID: deviceID, item: $0)) }
            .sorted { a, b in
                a.creationDate != b.creationDate
                    ? a.creationDate < b.creationDate
                    : a.fileName < b.fileName
            }

        let selected: [CatalogItem]
        switch scope {
        case .everything:
            selected = newItems
        case .oldest(let n):
            selected = Self.takeOldest(n, from: newItems)
        }

        let selectedBytes = selected.reduce(Int64(0)) { $0 + $1.catalogSize }
        let short = selectedBytes + Self.spaceMargin - freeBytes
        let spaceCheck: SpaceCheck = short > 0 ? .insufficient(shortBy: short) : .ok

        return ImportPlan(
            deviceID: deviceID, deviceName: deviceName, newItems: newItems, selected: selected,
            alreadyInLibrary: catalog.count - newItems.count, selectedBytes: selectedBytes,
            destinationPath: libraryPath, freeBytes: freeBytes, spaceCheck: spaceCheck)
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
