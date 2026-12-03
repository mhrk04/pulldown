import Foundation
import Testing
@testable import PulldownCore

private let deviceID = "dev-A"
private let libraryPath = "/Volumes/Photos/Pulldown"

private func item(_ name: String, day: Int, size: Int64 = 1_000_000, pair: String? = nil) -> CatalogItem {
    CatalogItem(
        handle: "h-\(name)-\(day)", fileName: name, catalogSize: size,
        creationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86_400),
        uti: name.hasSuffix(".MOV") ? "com.apple.quicktime-movie" : "public.heic",
        livePairKey: pair)
}

private func keys(_ items: [CatalogItem]) -> Set<String> {
    Set(items.map { deviceFileKey(deviceID: deviceID, item: $0) })
}

private func plan(
    _ catalog: [CatalogItem], scope: ImportScope, known: [CatalogItem] = [],
    freeBytes: Int64 = 100_000_000_000, skipped: [CatalogItem] = []
) throws -> ImportPlan {
    try ImportPlanner().plan(
        catalog: catalog, deviceID: deviceID, deviceName: "Test iPhone", scope: scope,
        knownKeys: keys(known), freeBytes: freeBytes, libraryPath: libraryPath,
        skippedKeys: keys(skipped))
}

@Suite struct ImportPlannerTests {
    // TC-001-4 (planner part)
    @Test func countsNewAndKnown() throws {
        let all = (1...5).map { item("IMG_\($0).HEIC", day: $0) }
        let p = try plan(all, scope: .everything, known: [all[0], all[3]], freeBytes: 42_000_000_000)
        #expect(p.newItems.count == 3)
        #expect(p.alreadyInLibrary == 2)
        #expect(p.destinationPath == libraryPath)
        #expect(p.freeBytes == 42_000_000_000)
        #expect(p.deviceID == deviceID)
        #expect(p.deviceName == "Test iPhone")
    }

    // TC-001-5a
    @Test func oldestNPicksOldestNew() throws {
        let known = item("IMG_0.HEIC", day: 0)
        let new = (1...10).map { item("IMG_\($0).HEIC", day: $0) }
        let catalog = ([known] + new).shuffled()
        let p = try plan(catalog, scope: .oldest(3), known: [known])
        #expect(p.selected.map(\.fileName) == ["IMG_1.HEIC", "IMG_2.HEIC", "IMG_3.HEIC"])
    }

    // TC-001-5b
    @Test func oldestNKeepsLivePair() throws {
        let catalog = [
            item("IMG_1.HEIC", day: 1),
            item("IMG_2.HEIC", day: 2),
            item("IMG_3.HEIC", day: 3, pair: "p3"),
            item("IMG_3.MOV", day: 3, pair: "p3"),
            item("IMG_4.HEIC", day: 4),
        ]
        let p = try plan(catalog, scope: .oldest(3))
        #expect(p.selected.count == 4)
        let names = Set(p.selected.map(\.fileName))
        #expect(names.contains("IMG_3.HEIC"))
        #expect(names.contains("IMG_3.MOV"))
        #expect(!names.contains("IMG_4.HEIC"))
    }

    @Test func pairHalfAlreadyImportedNotForced() throws {
        let still = item("IMG_3.HEIC", day: 3, pair: "p3")
        let movie = item("IMG_3.MOV", day: 3, pair: "p3")
        let p = try plan([still, movie], scope: .oldest(1), known: [still])
        #expect(p.selected.map(\.fileName) == ["IMG_3.MOV"])
    }

    // TC-001-6
    @Test func everythingSelectsAllNew() throws {
        let new = (1...7).map { item("IMG_\($0).HEIC", day: $0, size: Int64($0) * 1_000) }
        let known = [item("OLD_1.HEIC", day: 0), item("OLD_2.HEIC", day: 0)]
        let p = try plan(new + known, scope: .everything, known: known)
        #expect(p.selected.count == 7)
        #expect(p.selectedBytes == new.reduce(0) { $0 + $1.catalogSize })
        #expect(p.alreadyInLibrary == 2)
    }

    // TC-001-16
    @Test func insufficientSpace() throws {
        let catalog = (1...3).map { item("IMG_\($0).HEIC", day: $0, size: 500_000_000) }
        let short = try plan(catalog, scope: .everything, freeBytes: 2_000_000_000)
        #expect(short.selectedBytes == 1_500_000_000)
        #expect(short.spaceCheck == .insufficient(shortBy: 500_000_000))
        let ok = try plan(catalog, scope: .everything, freeBytes: 3_000_000_000)
        #expect(ok.spaceCheck == .ok)
        #expect(ImportPlanner.spaceMargin == 1_000_000_000)
    }

    // EC-001-5
    @Test func oldestNLargerThanNew() throws {
        let catalog = (1...4).map { item("IMG_\($0).HEIC", day: $0) }
        let p = try plan(catalog, scope: .oldest(100))
        #expect(p.selected.count == 4)
    }

    // EC-001-5b
    @Test func oldestZeroRejected() {
        let catalog = [item("IMG_1.HEIC", day: 1)]
        #expect(throws: PlanError.invalidCount) { try plan(catalog, scope: .oldest(0)) }
        #expect(throws: PlanError.invalidCount) { try plan(catalog, scope: .oldest(-1)) }
    }

    @Test func tieBreakByFileName() throws {
        let p = try plan([item("B.HEIC", day: 1), item("A.HEIC", day: 1)], scope: .everything)
        #expect(p.selected.map(\.fileName) == ["A.HEIC", "B.HEIC"])
        #expect(p.newItems.map(\.fileName) == ["A.HEIC", "B.HEIC"])
    }

    @Test func nothingNew() throws {
        let all = (1...3).map { item("IMG_\($0).HEIC", day: $0) }
        let p = try plan(all, scope: .everything, known: all)
        #expect(p.newItems.isEmpty)
        #expect(p.selected.isEmpty)
        #expect(p.alreadyInLibrary == 3)
        #expect(p.spaceCheck == .ok)
    }
    // M8.2 (AC4, AC17): items that were iCloud-only last time are not "new".
    @Test func skippedExcludedFromOldestN() throws {
        let all = (1...5).map { item("IMG_\($0).HEIC", day: $0) }
        let p = try plan(all, scope: .oldest(2), known: [all[4]], skipped: [all[0], all[1], all[4]])
        #expect(p.newItems.map(\.fileName) == ["IMG_3.HEIC", "IMG_4.HEIC"])
        #expect(p.selected.map(\.fileName) == ["IMG_3.HEIC", "IMG_4.HEIC"])
        // A known key counts as in the library even if it is also recorded as skipped.
        #expect(p.notOnDevice.map(\.fileName) == ["IMG_1.HEIC", "IMG_2.HEIC"])
        #expect(p.alreadyInLibrary == 1)
    }
    @Test func everythingRetriesSkippedLast() throws {
        let all = (1...4).map { item("IMG_\($0).HEIC", day: $0) }
        let p = try plan(all, scope: .everything, skipped: [all[0], all[2]])
        #expect(p.newItems.map(\.fileName) == ["IMG_2.HEIC", "IMG_4.HEIC"])
        #expect(p.selected.map(\.fileName) == ["IMG_2.HEIC", "IMG_4.HEIC", "IMG_1.HEIC", "IMG_3.HEIC"])
        #expect(p.notOnDevice.count == 2)
        #expect(p.alreadyInLibrary == 0)
    }

    // M8.5: twins (same name, size and second) each get their own `<key>#<handle>` key.
    @Test func twinKeysPerHandle() {
        let a = CatalogItem(
            handle: "h-a", fileName: "IMG_7.HEIC", catalogSize: 10, creationDate: Date(timeIntervalSince1970: 7),
            uti: "public.heic", livePairKey: nil)
        let b = CatalogItem(
            handle: "h-b", fileName: "IMG_7.HEIC", catalogSize: 10, creationDate: Date(timeIntervalSince1970: 7),
            uti: "public.heic", livePairKey: nil)
        let single = item("IMG_1.HEIC", day: 1)
        let keys = twinKeys(for: [b, single, a], deviceID: deviceID)
        let base = deviceFileKey(deviceID: deviceID, item: a)
        #expect(keys == [
            "h-a": base + "#h-a", "h-b": base + "#h-b",
            single.handle: deviceFileKey(deviceID: deviceID, item: single),
        ])
    }

    // M8.5: a twin is known only if its own key has a row; the base key alone proves nothing.
    @Test func twinKnownOnlyByOwnKey() throws {
        let a = CatalogItem(
            handle: "h-a", fileName: "IMG_7.HEIC", catalogSize: 10, creationDate: Date(timeIntervalSince1970: 7),
            uti: "public.heic", livePairKey: nil)
        let b = CatalogItem(
            handle: "h-b", fileName: "IMG_7.HEIC", catalogSize: 10, creationDate: Date(timeIntervalSince1970: 7),
            uti: "public.heic", livePairKey: nil)
        let base = deviceFileKey(deviceID: deviceID, item: a)
        let byBase = try ImportPlanner().plan(
            catalog: [a, b], deviceID: deviceID, deviceName: "Test iPhone", scope: .everything,
            knownKeys: [base], freeBytes: 100_000_000_000, libraryPath: libraryPath)
        #expect(Set(byBase.newItems.map(\.handle)) == ["h-a", "h-b"])
        let byOwn = try ImportPlanner().plan(
            catalog: [a, b], deviceID: deviceID, deviceName: "Test iPhone", scope: .everything,
            knownKeys: [base + "#h-b"], freeBytes: 100_000_000_000, libraryPath: libraryPath)
        #expect(byOwn.newItems.map(\.handle) == ["h-a"])
        #expect(byOwn.alreadyInLibrary == 1)
        #expect(byOwn.recordKeys["h-a"] == base + "#h-a")
    }

    // M9.1: the selected size and the space check count sidecar bytes.
    @Test func sizesIncludeSidecars() throws {
        let still = CatalogItem(
            handle: "h-live", fileName: "IMG_1.HEIC", catalogSize: 400_000_000,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000), uti: "public.heic", livePairKey: nil,
            sidecars: [
                SidecarItem(handle: "s-mov", fileName: "IMG_1.MOV", catalogSize: 500_000_000, kind: .liveVideo),
                SidecarItem(handle: "s-aae", fileName: "IMG_1.AAE", catalogSize: 100_000_000, kind: .adjustment),
            ])
        #expect(still.totalSize == 1_000_000_000)
        let plain = item("IMG_2.HEIC", day: 2, size: 500_000_000)
        let p = try plan([still, plain], scope: .everything, freeBytes: 2_000_000_000)
        #expect(p.selectedBytes == 1_500_000_000)
        #expect(p.spaceCheck == .insufficient(shortBy: 500_000_000))
        let retry = try plan([still], scope: .everything, skipped: [still])
        #expect(retry.retryBytes == 1_000_000_000)
    }

    // M9.1: an item with sidecars is in the library only when every part has a row.
    @Test func knownRequiresEverySidecarRow() throws {
        let still = CatalogItem(
            handle: "h-live", fileName: "IMG_1.HEIC", catalogSize: 10,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000), uti: "public.heic", livePairKey: nil,
            sidecars: [
                SidecarItem(handle: "s-mov", fileName: "IMG_1.MOV", catalogSize: 20, kind: .liveVideo),
                SidecarItem(handle: "s-aae", fileName: "IMG_1.AAE", catalogSize: 5, kind: .adjustment),
            ])
        let key = deviceFileKey(deviceID: deviceID, item: still)
        func planned(_ known: Set<String>) throws -> ImportPlan {
            try ImportPlanner().plan(
                catalog: [still], deviceID: deviceID, deviceName: "Test iPhone", scope: .everything,
                knownKeys: known, freeBytes: 100_000_000_000, libraryPath: libraryPath)
        }
        #expect(try planned([key]).newItems.count == 1)
        #expect(try planned([key, key + "|sidecar:liveVideo"]).newItems.count == 1)
        let all = try planned([key, key + "|sidecar:liveVideo", key + "|sidecar:adjustment"])
        #expect(all.newItems.isEmpty)
        #expect(all.alreadyInLibrary == 1)
    }

    // M8.5: iCloud-only retries don't count toward the space check.
    @Test func retriesExcludedFromSpaceCheck() throws {
        let new = item("IMG_1.HEIC", day: 1, size: 500_000_000)
        let retry = item("IMG_2.HEIC", day: 2, size: 4_000_000_000)
        let p = try plan([new, retry], scope: .everything, freeBytes: 2_000_000_000, skipped: [retry])
        #expect(p.selected.map(\.fileName) == ["IMG_1.HEIC", "IMG_2.HEIC"])
        #expect(p.selectedBytes == 500_000_000)
        #expect(p.retryBytes == 4_000_000_000)
        #expect(p.retryCount == 1)
        #expect(p.spaceCheck == .ok)
        let oldest = try plan([new, retry], scope: .oldest(5), freeBytes: 2_000_000_000, skipped: [retry])
        #expect(oldest.retryBytes == 0)
        #expect(oldest.retryCount == 0)
    }
}
