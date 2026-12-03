import AppKit
import SwiftUI
import PulldownAppCore
import PulldownCore
// SwiftUI also exports a `LibraryItem` (Xcode library previews); this one wins.
import struct PulldownCore.LibraryItem
import PulldownDevice

@main
enum Main {
    @MainActor
    static func main() {
        _ = AppSession.launchedAt
        if CommandLine.arguments.contains("--probe") {
            Probe.runAndExit()
        }
        if CommandLine.arguments.contains("--probe-live") {
            Probe.runAndExit(live: true)
        }
        PulldownApp.main()
    }
}

/// Hidden launch flags, used only for verification and demos:
/// - `--fake-device <n>`: use an in-app `DemoPhotoSource` with n items instead of a real iPhone.
/// - `--fake-disconnect-after <k>`: the fake device "unplugs" after k downloads.
/// - `--fake-delay-ms <ms>`: each fake download takes this long (default 0; 400 for
///   `--auto-flow progress`).
/// - `--library-defaults-suite <name>`: store the library location in `UserDefaults(suiteName:)`.
/// - `--library <parent path>`: call `chooseLibrary` with this folder at launch (no open panel).
/// - `--seed-demo <n>`: once the library is ready, import n generated photos (idempotent).
/// - `--open-first-item`: open the detail view for the newest item after launch.
/// - `--appearance dark|light`: force the app appearance.
/// - `--snapshot <png path>` [`--snapshot-delay <seconds>`, default 6]: render the main window
///   (or its open sheet) to a PNG from inside the app. Works when the window is not on screen,
///   for example under Stage Manager or on another Space.
/// - `--auto-flow <step>`: drive the import / free-up flow without input, through the same
///   `UIState` functions the buttons call, then snapshot. Steps: `plan` (import sheet, Oldest 20),
///   `progress` (start that import with slow fake downloads; snapshot mid-run), `interrupted`
///   (run Oldest 20 to the end; pair with `--fake-disconnect-after`), `resume` (plan Oldest 20,
///   snapshot `<png>-plan.png`, then import to the summary), `freeup` (open the Free Up Space
///   dialog) and `freeup-result` (confirm it as the "Delete from iPhone" button does). When a sheet
///   is open, the snapshot also writes the main window to `<png>-window.png`.
struct LaunchOptions {
    var fakeDeviceCount: Int?
    var fakeDisconnectAfter: Int?
    var fakeDelayMillis: Int?
    var autoFlow: String?
    var defaultsSuite: String?
    var libraryParent: URL?
    var seedDemoCount: Int?
    var openFirstItem = false
    var appearance: String?
    var snapshotPath: String?
    var snapshotDelay: Double = 6

    static func parse(_ args: [String]) -> LaunchOptions {
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var options = LaunchOptions()
        options.fakeDeviceCount = value(after: "--fake-device").flatMap { Int($0) }
        options.fakeDisconnectAfter = value(after: "--fake-disconnect-after").flatMap { Int($0) }
        options.fakeDelayMillis = value(after: "--fake-delay-ms").flatMap { Int($0) }
        options.autoFlow = value(after: "--auto-flow")
        options.defaultsSuite = value(after: "--library-defaults-suite")
        options.libraryParent = value(after: "--library").map { URL(fileURLWithPath: $0, isDirectory: true) }
        options.seedDemoCount = value(after: "--seed-demo").flatMap { Int($0) }
        options.openFirstItem = args.contains("--open-first-item")
        options.appearance = value(after: "--appearance")
        options.snapshotPath = value(after: "--snapshot")
        options.snapshotDelay = value(after: "--snapshot-delay").flatMap { Double($0) } ?? 6
        return options
    }
}

/// Builds the AppModel and keeps the device monitor (or fake stream) alive for the app's lifetime.
@MainActor
enum AppWiring {
    private static var monitor: DeviceMonitor?
    private static var fakeContinuation: AsyncStream<DeviceState>.Continuation?

    static func defaults(_ options: LaunchOptions) -> UserDefaults {
        options.defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    static func makeModel(_ options: LaunchOptions) -> AppModel {
        let defaults = defaults(options)
        let store = LibraryLocationStore(defaults: defaults)

        if let count = options.fakeDeviceCount {
            let delay = options.fakeDelayMillis ?? (options.autoFlow == "progress" ? 400 : 0)
            // A fixed anchor keeps the fake catalog (and its device file keys) stable across
            // launches, so a relaunch can resume.
            let demo = DemoPhotoSource(
                count: count, disconnectAfter: options.fakeDisconnectAfter, delayMillis: delay,
                now: AppModel.demoAnchor)
            let (stream, continuation) = AsyncStream.makeStream(of: DeviceState.self)
            continuation.yield(.ready(deviceID: demo.deviceID, name: demo.deviceName))
            fakeContinuation = continuation
            return AppModel(
                locationStore: store, deviceStates: stream,
                sourceProvider: { demo }, volumeSpace: SystemVolumeSpace(), defaults: defaults)
        }

        let monitor = DeviceMonitor()
        self.monitor = monitor
        monitor.start()
        return AppModel(
            locationStore: store, deviceStates: monitor.states,
            sourceProvider: { @MainActor in try await monitor.refreshCatalogSource() },
            volumeSpace: SystemVolumeSpace(), defaults: defaults)
    }
}

/// View-only state: alerts and the rebuild flow, shared between the window and menu commands.
@MainActor
@Observable
final class UIState {
    static let cellSizes: [CGFloat] = [100, 160, 240]
    static let cellSizeKey = "cellSize"

    var errorMessage: String?
    var confirmRebuild = false
    var rebuildReport: RebuildReport?
    var isRebuilding = false

    /// The selected grid item.
    var selectedID: Int64?
    /// The item under the pointer, for the hover overlay.
    var hoveredID: Int64?
    /// The item shown in the detail sheet.
    var detail: DetailState?

    /// Grid cell size, one of `cellSizes`, persisted in UserDefaults "cellSize".
    var cellSize: CGFloat {
        didSet { defaults.set(Int(cellSize), forKey: Self.cellSizeKey) }
    }

    @ObservationIgnored let thumbnailImages = ThumbnailImageCache()
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = CGFloat(defaults.integer(forKey: Self.cellSizeKey))
        cellSize = Self.cellSizes.contains(stored) ? stored : 160
    }

    var canGrow: Bool { cellSize < Self.cellSizes.last! }
    var canShrink: Bool { cellSize > Self.cellSizes.first! }

    func growCells() {
        if let next = Self.cellSizes.first(where: { $0 > cellSize }) { cellSize = next }
    }

    func shrinkCells() {
        if let next = Self.cellSizes.last(where: { $0 < cellSize }) { cellSize = next }
    }

    func selectedItem(in model: AppModel) -> LibraryItem? {
        guard let selectedID else { return nil }
        for section in model.sections {
            if let item = section.items.first(where: { $0.id == selectedID }) { return item }
        }
        return nil
    }

    func openDetail(_ item: LibraryItem, model: AppModel) {
        selectedID = item.id
        QuickLookController.shared.close()
        detail = DetailState(item: item, detail: model.detail(for: item))
    }

    func showSelectionInFinder(_ model: AppModel) {
        guard let item = selectedItem(in: model) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }

    // MARK: Import sheet

    static let defaultOldestCount = 500

    var importSheetShown = false
    /// Scope controls in the import sheet: "Oldest" with `oldestCount`, or "Everything".
    var importOldest = false
    var oldestCount = UIState.defaultOldestCount
    /// The last finished plan, kept on screen while a changed scope is re-planned.
    var lastPlan: ImportPlan?
    /// The interrupted/stopped banner text the user closed.
    var dismissedBanner: String?

    /// Import (⌘I): opens the sheet and plans with the current scope controls.
    func openImport(_ model: AppModel) {
        lastPlan = nil
        importSheetShown = true
        applyScope(model)
    }

    /// Writes the scope controls to `model.scope` and recomputes the plan.
    func applyScope(_ model: AppModel) {
        oldestCount = max(1, oldestCount)
        model.scope = importOldest ? .oldest(oldestCount) : .everything
        replan(model)
    }

    private func replan(_ model: AppModel) {
        Task {
            await model.preparePlan()
            if case .planned(let plan) = model.importState { lastPlan = plan }
        }
    }

    /// Start: runs the planned import; the sheet switches to progress, then the summary.
    func startImport(_ model: AppModel) async {
        await model.startImport()
    }

    func stopImport(_ model: AppModel) {
        Task { await model.cancelImport() }
    }

    /// Cancel or Done: closes the sheet. Does nothing while an import runs.
    func closeImport(_ model: AppModel) {
        guard !model.importState.isRunning else { return }
        model.importState = .idle
        lastPlan = nil
        importSheetShown = false
    }

    // MARK: Free Up Space

    /// The open confirmation dialog, with the exact set it describes.
    var pendingFreeUp: PendingFreeUp?
    var isDeleting = false
    var deletionResult: DeletionResult?

    var freeUpSheetShown: Bool { isDeleting || deletionResult != nil }

    /// Free Up Space (toolbar or banner): opens the confirmation dialog.
    func requestFreeUp(_ model: AppModel) {
        guard let set = model.eligible, let confirmation = model.confirmation() else { return }
        pendingFreeUp = PendingFreeUp(confirmation: confirmation, set: set)
    }

    /// Called only by the dialog's destructive "Delete from iPhone" button (and `--auto-flow
    /// freeup-result`, which stands in for that click).
    func confirmFreeUp(_ pending: PendingFreeUp, model: AppModel) async {
        pendingFreeUp = nil
        isDeleting = true
        let result = await model.freeUpSpace(pending.confirmation.confirm(pending.set))
        deletionResult = result
        isDeleting = false
    }

    func closeFreeUpResult() {
        deletionResult = nil
    }
}

/// A confirmation dialog's message and the eligible set it was computed from.
struct PendingFreeUp {
    let confirmation: DeletionConfirmation
    let set: EligibleSet
}

/// The app's single model, created once per process.
///
/// `@State` is not used here: in this SDK it is a macro (`SwiftUIMacros.StateMacro`) whose
/// compiler plugin ships only with Xcode, not the Command Line Tools. A process-lifetime
/// reference gives the same "one AppModel" guarantee, and `@Observable` tracking works on it.
@MainActor
enum AppSession {
    static let launchedAt = Date()
    static let options = LaunchOptions.parse(CommandLine.arguments)
    static let model = AppWiring.makeModel(options)
    static let ui = UIState(defaults: AppWiring.defaults(options))
}

/// One-line stdout log for verification runs (flushed so `open --stdout` sees it).
func verifyLog(_ message: String) {
    print("[pulldown] \(message)")
    fflush(stdout)
}

@MainActor
func millisSinceLaunch() -> Int {
    Int(Date().timeIntervalSince(AppSession.launchedAt) * 1000)
}

struct PulldownApp: App {
    private let options = AppSession.options
    private let model = AppSession.model
    private let ui = AppSession.ui

    var body: some Scene {
        WindowGroup("Pulldown") {
            RootView(model: model, ui: ui)
                .frame(minWidth: 900, minHeight: 600)
                .task { await launch() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Choose Library…") { LibraryPicker.choose(model: model, ui: ui) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("Show in Finder") { ui.showSelectionInFinder(model) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(ui.selectedID == nil)
            }
            CommandGroup(before: .sidebar) {
                Button("Larger Thumbnails") { ui.growCells() }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(!ui.canGrow)
                Button("Smaller Thumbnails") { ui.shrinkCells() }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!ui.canShrink)
                Divider()
            }
            CommandMenu("Library") {
                Button("Rebuild Index…") { ui.confirmRebuild = true }
                    .disabled(model.libraryState != .ready || ui.isRebuilding)
            }
        }
    }
}

extension PulldownApp {
    /// Opens the library, then applies the hidden verification flags.
    @MainActor
    private func launch() async {
        switch options.appearance {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        model.load()
        if let parent = options.libraryParent {
            do { try model.chooseLibrary(parent) } catch {
                ui.errorMessage = "Could not create the library: \(error.localizedDescription)"
            }
        }
        if options.seedDemoCount != nil,
           !AutoFlowGuard.allowsSeedDemo(fakeDevice: options.fakeDeviceCount != nil) {
            verifyLog("seed-demo: error: --seed-demo requires --fake-device; refusing")
        } else if let n = options.seedDemoCount {
            let start = Date()
            let result = await model.seedDemo(count: n)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            verifyLog("seed-demo: \(result?.copied ?? 0) new of \(n) in \(ms) ms")
        }
        if options.openFirstItem, let first = model.sections.first?.items.first {
            ui.openDetail(first, model: model)
        }
        if let step = options.autoFlow {
            guard AutoFlowGuard.allows(step: step, fakeDevice: options.fakeDeviceCount != nil) else {
                verifyLog("auto-flow: error: \(step) deletes from the iPhone and requires --fake-device; refusing")
                return
            }
            await AutoFlow.run(step, model: model, ui: ui, snapshotPath: options.snapshotPath)
        }
        if let path = options.snapshotPath {
            try? await Task.sleep(for: .seconds(options.snapshotDelay))
            WindowSnapshot.write(to: URL(fileURLWithPath: path))
        }
    }
}

/// `--auto-flow <step>`: presses the import / free-up buttons in code, via the same `UIState`
/// functions. The final snapshot is taken by `launch()` after `--snapshot-delay`.
@MainActor
enum AutoFlow {
    static let oldest = 20

    static func run(_ step: String, model: AppModel, ui: UIState, snapshotPath: String?) async {
        verifyLog("auto-flow: \(step)")
        switch step {
        case "plan":
            await openPlan(model, ui)
        case "progress":
            await openPlan(model, ui)
            Task { await ui.startImport(model) }
        case "interrupted":
            await openPlan(model, ui)
            await ui.startImport(model)
            logFinished(model)
        case "resume":
            await openPlan(model, ui)
            if let path = snapshotPath {
                try? await Task.sleep(for: .seconds(1))
                WindowSnapshot.write(to: URL(fileURLWithPath: suffixed(path, "-plan")), includeWindow: false)
            }
            await ui.startImport(model)
            logFinished(model)
        case "freeup", "freeup-result":
            guard await waitFor({ model.eligible != nil }) else {
                verifyLog("auto-flow: no eligible items")
                return
            }
            ui.requestFreeUp(model)
            verifyLog("auto-flow: dialog \(ui.pendingFreeUp?.confirmation.message ?? "not shown")")
            guard step == "freeup-result", let pending = ui.pendingFreeUp else { return }
            try? await Task.sleep(for: .seconds(1))
            await ui.confirmFreeUp(pending, model: model)
            if let r = ui.deletionResult {
                verifyLog("auto-flow: deleted \(r.deleted.count) mismatched \(r.mismatched.count) missing \(r.missing.count) failed \(r.failed.count)")
            }
        default:
            verifyLog("auto-flow: unknown step \(step)")
        }
    }

    /// Import (⌘I), then "Oldest" with N = 20, as the sheet controls would set them.
    private static func openPlan(_ model: AppModel, _ ui: UIState) async {
        ui.importOldest = true
        ui.oldestCount = oldest
        ui.openImport(model)
        _ = await waitFor({ if case .planned = model.importState { return true } else { return false } })
        if case .planned(let plan) = model.importState {
            verifyLog("auto-flow: plan \(plan.newItems.count) new, \(plan.alreadyInLibrary) already, \(plan.selected.count) selected")
        }
    }

    private static func logFinished(_ model: AppModel) {
        if case .finished(let result) = model.importState {
            verifyLog("auto-flow: finished \(result.session.status) copied \(result.copied); banner: \(model.bannerText ?? "none")")
        }
    }

    private static func waitFor(_ condition: () -> Bool, seconds: Double = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    static func suffixed(_ path: String, _ suffix: String) -> String {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        let base = url.deletingPathExtension().path
        return ext.isEmpty ? base + suffix : "\(base)\(suffix).\(ext)"
    }
}

/// Renders the app's main window (or its attached sheet) into a PNG, for verification.
@MainActor
enum WindowSnapshot {
    static func write(to url: URL, includeWindow: Bool = true) {
        guard let main = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil }) else {
            verifyLog("snapshot: no window")
            return
        }
        if let sheet = main.attachedSheet {
            render(sheet, to: url)
            if includeWindow {
                render(main, to: URL(fileURLWithPath: AutoFlow.suffixed(url.path, "-window")))
            }
        } else {
            render(main, to: url)
        }
    }

    private static func render(_ window: NSWindow, to url: URL) {
        verifyLog("snapshot: window \(type(of: window)) \(Int(window.frame.width))x\(Int(window.frame.height))")
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            verifyLog("snapshot: could not render")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let output = opaque(rep, appearance: window.effectiveAppearance)
        do {
            try output.representation(using: .png, properties: [:])?.write(to: url)
            verifyLog("snapshot: \(url.path) \(output.pixelsWide)x\(output.pixelsHigh)")
        } catch {
            verifyLog("snapshot: write failed \(error)")
        }
    }

    /// Puts the window's background colour behind the capture. Alert panels draw their
    /// background with a visual-effect view that `cacheDisplay` leaves transparent, which made
    /// their (light-on-dark) text invisible in the PNG.
    private static func opaque(_ rep: NSBitmapImageRep, appearance: NSAppearance) -> NSBitmapImageRep {
        guard let out = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: out)
        else { return rep }
        let bounds = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
        rep.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return out
    }
}

/// Shows the folder picker and creates/opens the library in the chosen folder.
@MainActor
enum LibraryPicker {
    static func choose(model: AppModel, ui: UIState) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Pulldown will create a “Pulldown Library” folder here."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.chooseLibrary(url)
        } catch {
            ui.errorMessage = "Could not use this folder: \(error.localizedDescription)"
        }
    }
}
