import Foundation
import PulldownAppCore
import PulldownCore
import PulldownDevice
import Testing

// MARK: - Harness

/// Polls `cond` every 10 ms for up to 2 s.
@MainActor
func waitUntil(_ cond: () -> Bool) async {
    let deadline = Date().addingTimeInterval(2)
    while !cond(), Date() < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
struct Harness {
    let model: AppModel
    let devices: AsyncStream<DeviceState>.Continuation
    let defaults: UserDefaults
    let source: TestPhotoSource

    init(
        defaults: UserDefaults = makeDefaults(), source: TestPhotoSource,
        space: any VolumeSpace = plentyOfSpace
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: DeviceState.self)
        self.devices = continuation
        self.defaults = defaults
        self.source = source
        self.model = AppModel(
            locationStore: LibraryLocationStore(defaults: defaults),
            deviceStates: stream,
            sourceProvider: { source },
            volumeSpace: space,
            defaults: defaults)
        model.load()
    }

    var readyState: DeviceState { .ready(deviceID: source.deviceID, name: source.deviceName) }

    /// Sends `.ready` for the test source and waits until the model reflects it.
    func connect() async {
        devices.yield(readyState)
        let expected = readyState
        await waitUntil { model.deviceState == expected }
    }

    /// Chooses a library in a fresh temp parent and returns the parent.
    @discardableResult
    func chooseFreshLibrary() throws -> URL {
        let parent = try makeTempDir()
        try model.chooseLibrary(parent)
        return parent
    }
}

@MainActor
func plannedPlan(_ model: AppModel) -> ImportPlan? {
    if case .planned(let plan) = model.importState { return plan }
    return nil
}

@MainActor
func finishedResult(_ model: AppModel) -> ImportSessionResult? {
    if case .finished(let result) = model.importState { return result }
    return nil
}

@MainActor
func isPlanned(_ model: AppModel) -> Bool { plannedPlan(model) != nil }

@MainActor
func isFinished(_ model: AppModel) -> Bool { finishedResult(model) != nil }

func itemCount(_ sections: [DaySection]) -> Int {
    sections.reduce(0) { $0 + $1.items.count }
}

/// Library ready, device ready, everything planned and imported.
@MainActor
func importedHarness(items: [(name: String, bytes: Data, created: Date)]) async throws -> (Harness, URL) {
    let h = Harness(source: TestPhotoSource(items: items))
    let parent = try h.chooseFreshLibrary()
    await h.connect()
    await h.model.preparePlan()
    await h.model.startImport()
    await waitUntil { isFinished(h.model) }
    return (h, parent)
}

// MARK: - Tests

@MainActor
@Suite struct AppModelTests {

    @Test func notChosenInitially() throws {
        let h = Harness(source: TestPhotoSource(items: []))
        #expect(h.model.libraryState == .notChosen)
        #expect(h.model.canImport == false)
    }

    /// TC-001-2 (AppModel part)
    @Test func missingDriveUnavailable() throws {
        let defaults = makeDefaults()
        let parent = try makeTempDir()
        let library = try Library.create(inParent: parent)
        try LibraryLocationStore(defaults: defaults).save(library.root)
        try FileManager.default.removeItem(at: parent)

        let h = Harness(defaults: defaults, source: TestPhotoSource(items: []))
        guard case .unavailable(let volumeName) = h.model.libraryState else {
            Issue.record("expected .unavailable, got \(h.model.libraryState)")
            return
        }
        #expect(!volumeName.isEmpty)
        #expect(h.model.canImport == false)
    }

    @Test func chooseLibraryMakesReady() throws {
        let defaults = makeDefaults()
        let h = Harness(defaults: defaults, source: TestPhotoSource(items: []))
        let parent = try h.chooseFreshLibrary()
        #expect(h.model.libraryState == .ready)

        var isDir: ObjCBool = false
        let root = parent.appendingPathComponent(Library.folderName)
        #expect(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue)

        let again = Harness(defaults: defaults, source: TestPhotoSource(items: []))
        #expect(again.model.libraryState == .ready)
    }

    /// TC-001-29
    @Test func browseWithoutDevice() async throws {
        let defaults = makeDefaults()
        let source = TestPhotoSource(items: try testItems(count: 3))
        let first = Harness(defaults: defaults, source: source)
        let parent = try first.chooseFreshLibrary()

        // Rows imported earlier, outside this model.
        let library = try Library.open(at: parent.appendingPathComponent(Library.folderName))
        let plan = try ImportPlanner().plan(
            catalog: try await source.catalog(), deviceID: source.deviceID, deviceName: source.deviceName,
            scope: .everything, knownKeys: [], freeBytes: 1 << 50, libraryPath: library.root.path)
        let result = await ImportExecutor(library: library, source: source).run(plan)
        #expect(result.copied == 3)

        let h = Harness(defaults: defaults, source: source)
        h.devices.yield(.noDevice)
        await waitUntil { h.model.deviceState == .noDevice }
        h.model.refreshBrowser()
        #expect(h.model.libraryState == .ready)
        #expect(h.model.deviceState == .noDevice)
        #expect(!h.model.sections.isEmpty)
        #expect(itemCount(h.model.sections) == 3)
        #expect(h.model.counts != nil)
    }

    /// TC-001-31
    @Test func lockedPhoneMessage() async throws {
        let h = Harness(source: TestPhotoSource(items: []))
        h.devices.yield(.needsUnlockAndTrust(name: "iPhone"))
        await waitUntil { h.model.deviceState == .needsUnlockAndTrust(name: "iPhone") }
        #expect(h.model.deviceState == .needsUnlockAndTrust(name: "iPhone"))
        #expect(h.model.deviceStatusText == "Unlock your iPhone and tap Trust")
    }

    @Test func canImportMatrix() async throws {
        // Library not chosen, device ready.
        let notChosen = Harness(source: TestPhotoSource(items: []))
        await notChosen.connect()
        #expect(notChosen.model.libraryState == .notChosen)
        #expect(notChosen.model.canImport == false)

        // Library unavailable, device ready.
        let defaults = makeDefaults()
        let parent = try makeTempDir()
        try LibraryLocationStore(defaults: defaults).save(try Library.create(inParent: parent).root)
        try FileManager.default.removeItem(at: parent)
        let unavailable = Harness(defaults: defaults, source: TestPhotoSource(items: []))
        await unavailable.connect()
        #expect(unavailable.model.canImport == false)

        // Library ready, no device / locked device.
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 1)))
        try h.chooseFreshLibrary()
        #expect(h.model.canImport == false)
        h.devices.yield(.needsUnlockAndTrust(name: "iPhone"))
        await waitUntil { h.model.deviceState == .needsUnlockAndTrust(name: "iPhone") }
        #expect(h.model.canImport == false)

        // Library ready, device ready, idle: the only true case.
        await h.connect()
        #expect(h.model.canImport == true)

        // Library ready, device ready, import running.
        h.model.importState = .running(ImportProgress(
            completedItems: 0, totalItems: 1, completedBytes: 0, totalBytes: 1,
            bytesPerSecond: 0, estimatedSecondsRemaining: nil))
        #expect(h.model.canImport == false)
    }

    @Test func planThenImport() async throws {
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 3)))
        try h.chooseFreshLibrary()
        await h.connect()

        await h.model.preparePlan()
        #expect(plannedPlan(h.model)?.newItems.count == 3)

        await h.model.startImport()
        await waitUntil { isFinished(h.model) }
        #expect(finishedResult(h.model)?.copied == 3)

        await waitUntil { itemCount(h.model.sections) == 3 }
        #expect(itemCount(h.model.sections) == 3)
    }

    @Test func oldestScope() async throws {
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 4)))
        try h.chooseFreshLibrary()
        await h.connect()
        h.model.scope = .oldest(2)
        await h.model.preparePlan()
        #expect(plannedPlan(h.model)?.selected.count == 2)
    }

    @Test func interruptedBannerCopy() async throws {
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 5), disconnectAfter: 2))
        try h.chooseFreshLibrary()
        await h.connect()
        await h.model.preparePlan()
        await h.model.startImport()
        await waitUntil { h.model.bannerText != nil }
        #expect(h.model.bannerText
            == "Import stopped: iPhone disconnected. 2 of 5 copied. Reconnect and press Import to continue.")
    }

    @Test func iCloudSummaryCopy() async throws {
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 3), failNames: ["IMG_0002.JPG"]))
        try h.chooseFreshLibrary()
        await h.connect()
        await h.model.preparePlan()
        await h.model.startImport()
        await waitUntil { isFinished(h.model) }
        #expect(h.model.summaryLines.contains("1 items are stored only in iCloud and were skipped."))
    }

    @Test func eligibleRefreshesAfterImport() async throws {
        let (h, _) = try await importedHarness(items: try testItems(count: 3))
        await waitUntil { h.model.eligible?.items.count == 3 }
        let eligible = try #require(h.model.eligible)
        #expect(eligible.items.count == 3)
        let size = ByteCountFormatter.string(fromByteCount: eligible.totalBytes, countStyle: .file)
        #expect(h.model.eligibleBannerText == "3 items (\(size)) on this iPhone are safely in your library.")
    }

    @Test func freeUpSpaceFlow() async throws {
        let (h, _) = try await importedHarness(items: try testItems(count: 3))
        await waitUntil { h.model.eligible?.items.count == 3 }
        let eligible = try #require(h.model.eligible)
        let confirmation = try #require(h.model.confirmation())
        #expect(confirmation.count == 3)

        let result = await h.model.freeUpSpace(confirmation.confirm(eligible))
        #expect(result.deleted.count == 3)

        await waitUntil { h.model.eligible?.items.isEmpty == true }
        #expect(h.model.eligible?.items.count == 0)
        #expect(h.model.eligibleBannerText == nil)
    }

    @Test func insufficientSpaceBlocksStart() async throws {
        let h = Harness(
            source: TestPhotoSource(items: try testItems(count: 3)), space: FixedVolumeSpace(bytes: 1))
        let parent = try h.chooseFreshLibrary()
        await h.connect()
        await h.model.preparePlan()
        let plan = try #require(plannedPlan(h.model))
        guard case .insufficient = plan.spaceCheck else {
            Issue.record("expected .insufficient, got \(plan.spaceCheck)")
            return
        }

        await h.model.startImport()
        #expect(isPlanned(h.model))
        let library = try Library.open(at: parent.appendingPathComponent(Library.folderName))
        #expect(try library.index.itemCount() == 0)
    }

    @Test func searchDebounced() async throws {
        var items = try testItems(count: 2)
        items += try testItems(count: 1, prefix: "DSC_", startSeed: 3)
        let (h, _) = try await importedHarness(items: items)
        await waitUntil { itemCount(h.model.sections) == 3 }
        #expect(itemCount(h.model.sections) == 3)

        h.model.searchText = "IMG"
        let deadline = Date().addingTimeInterval(1)
        while itemCount(h.model.sections) != 2, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(itemCount(h.model.sections) == 2)
        let names = h.model.sections.flatMap(\.items).map(\.record.originalFilename)
        #expect(names.allSatisfy { $0.hasPrefix("IMG_") })
    }
    // M8.2 (AC4, AC17): the import sheet line counts iCloud-only items separately.
    @Test func planSummaryCountsNotOnDevice() async throws {
        let h = Harness(source: TestPhotoSource(items: try testItems(count: 3), failNames: ["IMG_0002.JPG"]))
        try h.chooseFreshLibrary()
        await h.connect()
        await h.model.preparePlan()
        let first = try #require(plannedPlan(h.model))
        #expect(AppModel.planSummaryText(for: first) == "3 new · 0 already in library")
        await h.model.startImport()
        await waitUntil { isFinished(h.model) }
        await h.model.preparePlan()
        let second = try #require(plannedPlan(h.model))
        #expect(AppModel.planSummaryText(for: second) == "0 new · 2 already in library · 1 not on this iPhone")
        #expect(second.selected.map(\.fileName) == ["IMG_0002.JPG"])
        // M8.5: the size line counts retries separately.
        #expect(AppModel.planSizeText(for: first).hasSuffix("(3 items)"))
        #expect(AppModel.planSizeText(for: second).hasSuffix("(0 items) (+1 iCloud-only retry)"))
    }

    // M8.5: "1 item" vs "N items".
    @Test func itemCountPlurals() {
        #expect(itemCountText(0) == "0 items")
        #expect(itemCountText(1) == "1 item")
        #expect(itemCountText(2) == "2 items")
    }

    @Test func eligibleBannerSingular() async throws {
        let (h, _) = try await importedHarness(items: try testItems(count: 1))
        await waitUntil { h.model.eligible?.items.count == 1 }
        let eligible = try #require(h.model.eligible)
        let size = ByteCountFormatter.string(fromByteCount: eligible.totalBytes, countStyle: .file)
        #expect(h.model.eligibleBannerText == "1 item (\(size)) on this iPhone is safely in your library.")
    }
}

