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
        PulldownApp.main()
    }
}

/// Hidden launch flags, used only for verification and demos:
/// - `--fake-device <n>`: use an in-app `DemoPhotoSource` with n items instead of a real iPhone.
/// - `--fake-disconnect-after <k>`: the fake device "unplugs" after k downloads.
/// - `--library-defaults-suite <name>`: store the library location in `UserDefaults(suiteName:)`.
/// - `--library <parent path>`: call `chooseLibrary` with this folder at launch (no open panel).
/// - `--seed-demo <n>`: once the library is ready, import n generated photos (idempotent).
/// - `--open-first-item`: open the detail view for the newest item after launch.
/// - `--appearance dark|light`: force the app appearance.
/// - `--snapshot <png path>` [`--snapshot-delay <seconds>`, default 6]: render the main window
///   (or its open sheet) to a PNG from inside the app. Works when the window is not on screen,
///   for example under Stage Manager or on another Space.
struct LaunchOptions {
    var fakeDeviceCount: Int?
    var fakeDisconnectAfter: Int?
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
            let demo = DemoPhotoSource(count: count, disconnectAfter: options.fakeDisconnectAfter)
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
        if let n = options.seedDemoCount {
            let start = Date()
            let result = await model.seedDemo(count: n)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            verifyLog("seed-demo: \(result?.copied ?? 0) new of \(n) in \(ms) ms")
        }
        if options.openFirstItem, let first = model.sections.first?.items.first {
            ui.openDetail(first, model: model)
        }
        if let path = options.snapshotPath {
            try? await Task.sleep(for: .seconds(options.snapshotDelay))
            WindowSnapshot.write(to: URL(fileURLWithPath: path))
        }
    }
}

/// Renders the app's main window (or its attached sheet) into a PNG, for verification.
@MainActor
enum WindowSnapshot {
    static func write(to url: URL) {
        guard let main = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil }) else {
            verifyLog("snapshot: no window")
            return
        }
        let window = main.attachedSheet ?? main
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            verifyLog("snapshot: could not render")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            verifyLog("snapshot: \(url.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        } catch {
            verifyLog("snapshot: write failed \(error)")
        }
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
