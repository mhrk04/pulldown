import AppKit
import SwiftUI
import PulldownAppCore
import PulldownCore
import PulldownDevice

@main
enum Main {
    @MainActor
    static func main() {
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
struct LaunchOptions {
    var fakeDeviceCount: Int?
    var fakeDisconnectAfter: Int?
    var defaultsSuite: String?
    var libraryParent: URL?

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
        return options
    }
}

/// Builds the AppModel and keeps the device monitor (or fake stream) alive for the app's lifetime.
@MainActor
enum AppWiring {
    private static var monitor: DeviceMonitor?
    private static var fakeContinuation: AsyncStream<DeviceState>.Continuation?

    static func makeModel(_ options: LaunchOptions) -> AppModel {
        let defaults = options.defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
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
    var errorMessage: String?
    var confirmRebuild = false
    var rebuildReport: RebuildReport?
    var isRebuilding = false
}

/// The app's single model, created once per process.
///
/// `@State` is not used here: in this SDK it is a macro (`SwiftUIMacros.StateMacro`) whose
/// compiler plugin ships only with Xcode, not the Command Line Tools. A process-lifetime
/// reference gives the same "one AppModel" guarantee, and `@Observable` tracking works on it.
@MainActor
enum AppSession {
    static let options = LaunchOptions.parse(CommandLine.arguments)
    static let model = AppWiring.makeModel(options)
    static let ui = UIState()
}

struct PulldownApp: App {
    private let options = AppSession.options
    private let model = AppSession.model
    private let ui = AppSession.ui

    var body: some Scene {
        WindowGroup("Pulldown") {
            RootView(model: model, ui: ui)
                .frame(minWidth: 900, minHeight: 600)
                .task {
                    model.load()
                    if let parent = options.libraryParent {
                        do { try model.chooseLibrary(parent) } catch {
                            ui.errorMessage = "Could not create the library: \(error.localizedDescription)"
                        }
                    }
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Choose Library…") { LibraryPicker.choose(model: model, ui: ui) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandMenu("Library") {
                Button("Rebuild Index…") { ui.confirmRebuild = true }
                    .disabled(model.libraryState != .ready || ui.isRebuilding)
            }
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
