import Foundation
import Observation
import PulldownCore
import PulldownDevice

public enum LibraryState: Equatable, Sendable {
    case notChosen
    case unavailable(volumeName: String)
    case ready
}

public enum ImportUIState: Sendable {
    case idle
    case planning
    case planned(ImportPlan)
    case running(ImportProgress)
    case finished(ImportSessionResult)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

public enum AppModelError: Error, Equatable {
    case libraryNotReady
}

/// App state shared by the SwiftUI views: library location, device, import, browser and free-up.
@MainActor
@Observable
public final class AppModel {
    public static let searchDebounce: Duration = .milliseconds(150)
    static let shownConvertedTipKey = "shownConvertedTip"

    static let iCloudCopySuffix = " items are stored only in iCloud and were skipped."
    static let convertedTip =
        "Your iPhone converted some photos while sending. For exact originals, set Settings > Apps > Photos > Transfer to Mac or PC to Keep Originals."

    public private(set) var libraryState: LibraryState = .notChosen
    public private(set) var deviceState: DeviceState = .noDevice
    public var importState: ImportUIState = .idle
    public var scope: ImportScope = .everything
    public var filter: BrowserFilter = .all {
        didSet { if filter != oldValue { refreshBrowser() } }
    }
    public var searchText: String = "" {
        didSet { if searchText != oldValue { scheduleSearch() } }
    }
    public private(set) var sections: [DaySection] = []
    public private(set) var counts: SidebarCounts?
    public private(set) var eligible: EligibleSet?
    public private(set) var bannerText: String?
    public private(set) var summaryLines: [String] = []
    /// The thumbnail cache of the open library, shared by every grid cell.
    public private(set) var thumbnails: ThumbnailStore?

    public var canImport: Bool {
        guard libraryState == .ready, !importState.isRunning else { return false }
        if case .ready = deviceState { return true }
        return false
    }

    public var deviceStatusText: String {
        switch deviceState {
        case .noDevice: return "No iPhone connected"
        case .needsUnlockAndTrust: return "Unlock your iPhone and tap Trust"
        case .loadingCatalog(let name): return "Reading \(name)…"
        case .ready(_, let name): return name
        case .accessDenied: return "Pulldown can't access this iPhone"
        }
    }

    public var eligibleBannerText: String? {
        guard let eligible, !eligible.items.isEmpty else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: eligible.totalBytes, countStyle: .file)
        let count = eligible.items.count
        let verb = count == 1 ? "is" : "are"
        return "\(itemCountText(count)) (\(size)) on this iPhone \(verb) safely in your library."
    }

    @ObservationIgnored private let locationStore: LibraryLocationStore
    @ObservationIgnored private let sourceProvider: () async throws -> any PhotoSource
    @ObservationIgnored private let volumeSpace: any VolumeSpace
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var query: BrowserQuery?
    @ObservationIgnored private var executor: ImportExecutor?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(
        locationStore: LibraryLocationStore,
        deviceStates: AsyncStream<DeviceState>,
        sourceProvider: @escaping () async throws -> any PhotoSource,
        volumeSpace: any VolumeSpace,
        defaults: UserDefaults = .standard
    ) {
        self.locationStore = locationStore
        self.sourceProvider = sourceProvider
        self.volumeSpace = volumeSpace
        self.defaults = defaults
        // Holds `self` weakly, so the loop ends once the model is gone.
        Task { [weak self] in
            for await state in deviceStates {
                guard let self else { return }
                self.handleDevice(state)
            }
        }
    }

    // MARK: Library

    /// Resolves the saved library location and opens it when the drive is present.
    public func load() {
        switch locationStore.resolve() {
        case .none:
            setLibrary(nil, state: .notChosen)
        case .unavailable(let volumeName, _):
            setLibrary(nil, state: .unavailable(volumeName: volumeName))
        case .available(let root):
            if let opened = try? Library.open(at: root) {
                setLibrary(opened, state: .ready)
            } else {
                setLibrary(nil, state: .notChosen)
            }
        }
    }

    /// Creates (or opens) `parent/Pulldown Library` and remembers its root.
    public func chooseLibrary(_ parent: URL) throws {
        let created = try Library.create(inParent: parent)
        try locationStore.save(created.root)
        setLibrary(created, state: .ready)
        Task { await self.refreshEligible() }
    }

    private func setLibrary(_ newLibrary: Library?, state: LibraryState) {
        library = newLibrary
        query = newLibrary.map { BrowserQuery(library: $0) }
        thumbnails = newLibrary.map { ThumbnailStore(library: $0) }
        libraryState = state
        eligible = nil
        refreshBrowser()
    }

    // MARK: Device

    private func handleDevice(_ state: DeviceState) {
        deviceState = state
        if case .ready = state {
            Task { await self.refreshEligible() }
        } else {
            eligible = nil
        }
    }

    // MARK: Import

    public func preparePlan() async {
        guard let library, libraryState == .ready else {
            importState = .failed("Choose a library folder first.")
            return
        }
        importState = .planning
        do {
            let source = try await sourceProvider()
            let catalog = try await source.catalog()
            let known = try library.index.knownDeviceFileKeys(deviceID: source.deviceID)
            let free = try volumeSpace.availableBytes(at: library.root)
            let plan = try ImportPlanner().plan(
                catalog: catalog, deviceID: source.deviceID, deviceName: source.deviceName,
                scope: scope, knownKeys: known, freeBytes: free, libraryPath: library.root.path,
                skippedKeys: try library.index.skippedKeys(deviceID: source.deviceID))
            importState = .planned(plan)
        } catch {
            importState = .failed("Could not prepare the import: \(error)")
        }
    }

    /// The import sheet's count line: "N new · M already in library · K not on this iPhone".
    /// The last part is left out when no item was iCloud-only at an earlier import.
    public nonisolated static func planSummaryText(for plan: ImportPlan) -> String {
        var text = "\(plan.newItems.count) new · \(plan.alreadyInLibrary) already in library"
        if !plan.notOnDevice.isEmpty { text += " · \(plan.notOnDevice.count) not on this iPhone" }
        return text
    }

    /// The import sheet's size line: "About <size> (N items)", plus "(+K iCloud-only retries)"
    /// when Everything retries earlier iCloud-only items. Retries are not in the size.
    public nonisolated static func planSizeText(for plan: ImportPlan) -> String {
        let size = ByteCountFormatter.string(fromByteCount: plan.selectedBytes, countStyle: .file)
        var text = "About \(size) (\(itemCountText(plan.selected.count - plan.retryCount)))"
        if plan.retryCount > 0 {
            let noun = plan.retryCount == 1 ? "retry" : "retries"
            text += " (+\(plan.retryCount) iCloud-only \(noun))"
        }
        return text
    }

    /// Runs the planned import. Does nothing unless a plan with enough space is ready.
    public func startImport() async {
        guard case .planned(let plan) = importState, plan.spaceCheck == .ok,
              let library, libraryState == .ready
        else { return }
        let source: any PhotoSource
        do {
            source = try await sourceProvider()
        } catch {
            importState = .failed("Could not reach the iPhone: \(error)")
            return
        }
        bannerText = nil
        summaryLines = []
        let run = ImportExecutor(library: library, source: source)
        executor = run
        importState = .running(ImportProgress(
            completedItems: 0, totalItems: plan.selected.count, completedBytes: 0,
            totalBytes: plan.selectedBytes, bytesPerSecond: 0, estimatedSecondsRemaining: nil))
        let result = await run.run(plan) { [weak self] progress in
            Task { @MainActor in
                guard let self, self.importState.isRunning else { return }
                self.importState = .running(progress)
            }
        }
        executor = nil
        finish(result, plan: plan)
        refreshBrowser()
        await refreshEligible()
    }

    public func cancelImport() async {
        await executor?.cancel()
    }

    private func finish(_ result: ImportSessionResult, plan: ImportPlan) {
        let session = result.session
        let total = plan.selected.count
        switch session.status {
        case .interrupted:
            bannerText = "Import stopped: iPhone disconnected. \(session.copied) of \(total) copied. Reconnect and press Import to continue."
        case .cancelled:
            bannerText = "Import stopped. \(session.copied) of \(total) copied."
        case .completed, .running:
            bannerText = nil
        }
        var lines = ["\(session.copied) copied", "\(session.skippedExisting) already in library"]
        if !result.notOnDevice.isEmpty {
            lines.append("\(result.notOnDevice.count)" + Self.iCloudCopySuffix)
        }
        if session.failed > 0 { lines.append("\(session.failed) failed") }
        if session.convertedByDevice, !defaults.bool(forKey: Self.shownConvertedTipKey) {
            lines.append(Self.convertedTip)
            defaults.set(true, forKey: Self.shownConvertedTipKey)
        }
        summaryLines = lines
        importState = .finished(result)
    }

    // MARK: Free Up Space

    public func confirmation() -> DeletionConfirmation? {
        guard let eligible, !eligible.items.isEmpty else { return nil }
        return DeletionConfirmation(set: eligible)
    }

    public func freeUpSpace(_ c: ConfirmedDeletion) async -> DeletionResult {
        guard let library else {
            return DeletionResult(failed: c.set.items.map { ($0, "The library is not available.") })
        }
        let source: any PhotoSource
        do {
            source = try await sourceProvider()
        } catch {
            return DeletionResult(failed: c.set.items.map { ($0, "Could not reach the iPhone: \(error)") })
        }
        let result = await DeletionExecutor().run(c, source: source, library: library, now: { Date() })
        refreshBrowser()
        await refreshEligible()
        return result
    }

    /// Recomputes the items on the device that are safely in the library.
    private func refreshEligible() async {
        guard let library, libraryState == .ready, case .ready = deviceState else {
            eligible = nil
            return
        }
        do {
            let source = try await sourceProvider()
            let catalog = try await source.catalog()
            eligible = try DeletionPlanner().eligible(
                catalog: catalog, deviceID: source.deviceID, index: library.index)
        } catch {
            eligible = nil
        }
    }

    // MARK: Index / browser

    public func rebuildIndex() async throws -> RebuildReport {
        guard let library else { throw AppModelError.libraryNotReady }
        let report = try await IndexRebuilder().rebuild(library, inspector: MediaInspector())
        refreshBrowser()
        return report
    }

    /// Recomputes sections and sidebar counts for the current filter and search.
    public func refreshBrowser() {
        guard let query else {
            sections = []
            counts = nil
            return
        }
        let search = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        sections = (try? query.sections(filter: filter, search: search.isEmpty ? nil : search)) ?? []
        counts = try? query.counts()
    }

    /// Formatted metadata for the detail pane, or nil when no library is open.
    public func detail(for item: LibraryItem) -> ItemDetail? {
        try? query?.detail(for: item)
    }

    // MARK: Demo seeding

    /// Fixed so the generated capture dates (and so the device file keys) match across runs.
    public static let demoAnchor = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01 UTC

    /// Imports `count` generated photos from a `DemoPhotoSource` through the normal planner and
    /// executor, without device UI. Running it again imports only what is missing.
    /// Returns the session result, or nil when nothing was imported.
    @discardableResult
    public func seedDemo(count: Int) async -> ImportSessionResult? {
        guard let library, libraryState == .ready, count > 0 else { return nil }
        let source = DemoPhotoSource(
            count: count, deviceID: "demo-seed", name: "Demo Seed", now: Self.demoAnchor)
        do {
            let catalog = try await source.catalog()
            let known = try library.index.knownDeviceFileKeys(deviceID: source.deviceID)
            let free = try volumeSpace.availableBytes(at: library.root)
            let plan = try ImportPlanner().plan(
                catalog: catalog, deviceID: source.deviceID, deviceName: source.deviceName,
                scope: .everything, knownKeys: known, freeBytes: free, libraryPath: library.root.path,
                skippedKeys: try library.index.skippedKeys(deviceID: source.deviceID))
            guard !plan.selected.isEmpty, plan.spaceCheck == .ok else { return nil }
            let result = await ImportExecutor(library: library, source: source).run(plan)
            refreshBrowser()
            return result
        } catch {
            return nil
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.searchDebounce)
            guard !Task.isCancelled else { return }
            self?.refreshBrowser()
        }
    }
}
