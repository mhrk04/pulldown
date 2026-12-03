import Foundation
import PulldownAppCore
import PulldownCore
import Testing

@MainActor
@Suite struct SeedDemoTests {
    @Test func seedImportsThenIsIdempotent() async throws {
        let h = Harness(source: TestPhotoSource(items: []))
        try h.chooseFreshLibrary()

        let first = await h.model.seedDemo(count: 6)
        #expect(first?.copied == 6)
        #expect(itemCount(h.model.sections) == 6)

        let again = await h.model.seedDemo(count: 6)
        #expect(again == nil)  // nothing new, and no empty session recorded
        #expect(itemCount(h.model.sections) == 6)
        #expect(h.model.counts?.sessions.count == 1)
    }

    @Test func seedNeedsReadyLibrary() async {
        let h = Harness(source: TestPhotoSource(items: []))
        #expect(await h.model.seedDemo(count: 3) == nil)
    }

    @Test func thumbnailsAndDetailFollowLibrary() async throws {
        let h = Harness(source: TestPhotoSource(items: []))
        #expect(h.model.thumbnails == nil)
        try h.chooseFreshLibrary()
        await h.model.seedDemo(count: 1)
        let item = try #require(h.model.sections.first?.items.first)
        let store = try #require(h.model.thumbnails)
        #expect(store.cachedURL(for: item) == nil)
        let url = try await store.thumbnail(for: item)
        #expect(store.cachedURL(for: item) == url)
        #expect(h.model.detail(for: item)?.camera == "Pulldown Demo iPhone")
    }
}

@Suite struct GridNavigatorTests {
    // Two sections at 3 columns:  [1 2 3 / 4 5]  and  [6 7 8 / 9]
    let grid: [[Int64]] = [[1, 2, 3, 4, 5], [6, 7, 8, 9]]

    @Test func columnsFromWidth() {
        #expect(GridNavigator.columns(width: 484, cellSize: 160) == 3)
        #expect(GridNavigator.columns(width: 100, cellSize: 160) == 1)
        #expect(GridNavigator.columns(width: 0, cellSize: 160) == 1)
    }

    @Test func leftRightCrossSections() {
        #expect(GridNavigator.move(.right, from: 5, in: grid, columns: 3) == 6)
        #expect(GridNavigator.move(.left, from: 6, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.left, from: 1, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.right, from: 9, in: grid, columns: 3) == 9)
    }

    @Test func upDownKeepColumnAcrossSections() {
        #expect(GridNavigator.move(.down, from: 2, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.down, from: 3, in: grid, columns: 3) == 5)  // short last row
        #expect(GridNavigator.move(.down, from: 5, in: grid, columns: 3) == 7)  // next section, col 1
        #expect(GridNavigator.move(.up, from: 7, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.up, from: 8, in: grid, columns: 3) == 5)    // col 2 clamps
        #expect(GridNavigator.move(.up, from: 9, in: grid, columns: 3) == 6)
        #expect(GridNavigator.move(.up, from: 2, in: grid, columns: 3) == 2)
        #expect(GridNavigator.move(.down, from: 9, in: grid, columns: 3) == 9)
    }

    @Test func noSelectionSelectsFirst() {
        #expect(GridNavigator.move(.down, from: nil, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.down, from: 42, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.down, from: nil, in: [[], []], columns: 3) == nil)
    }
}

@MainActor
@Suite struct DemoPhotoSourceTests {
    @Test func delayMillisSlowsEachDownload() async throws {
        let source = DemoPhotoSource(count: 1, delayMillis: 200, now: AppModel.demoAnchor)
        let item = try #require(try await source.catalog().first)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-delay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = ContinuousClock()
        let start = clock.now
        let url = try await source.download(item, into: dir)
        #expect(clock.now - start >= .milliseconds(200))
        #expect(try Data(contentsOf: url).count == Int(item.catalogSize))
    }

    @Test func fixedAnchorGivesSameCatalogAcrossInstances() async throws {
        // A relaunch with `--fake-device` must see the same device file keys to resume.
        let a = try await DemoPhotoSource(count: 5, now: AppModel.demoAnchor).catalog()
        let b = try await DemoPhotoSource(count: 5, now: AppModel.demoAnchor).catalog()
        #expect(a.map { deviceFileKey(deviceID: "demo-device", item: $0) }
            == b.map { deviceFileKey(deviceID: "demo-device", item: $0) })
    }
}

// M9.1: the demo iPhone can attach AAE edit sidecars; they are imported, hidden and counted.
@Suite struct DemoSidecarTests {
    @Test func demoSidecarsImportHiddenAndEligible() async throws {
        let lib = try Library.create(inParent: try makeTempDir())
        let source = DemoPhotoSource(
            count: 4, deviceID: "demo-aae", now: Date(timeIntervalSince1970: 1_767_225_600), adjustmentEvery: 2)
        let catalog = try await source.catalog()
        #expect(catalog.filter { !$0.sidecars.isEmpty }.map(\.fileName) == ["IMG_0002.JPG", "IMG_0004.JPG"])
        let plan = try ImportPlanner().plan(
            catalog: catalog, deviceID: source.deviceID, deviceName: source.deviceName, scope: .everything,
            knownKeys: [], freeBytes: 1 << 50, libraryPath: lib.root.path)
        let r = await ImportExecutor(library: lib, source: source).run(plan)
        #expect(r.copied == 4)
        #expect(r.failed.isEmpty)
        #expect(try lib.index.itemCount() == 6)
        #expect(try BrowserQuery(library: lib).counts().all == 4)
        let set = try DeletionPlanner().eligible(catalog: catalog, deviceID: source.deviceID, index: lib.index)
        #expect(set.items.count == 4)
        #expect(set.totalBytes == catalog.reduce(Int64(0)) { $0 + $1.totalSize })
    }
}
