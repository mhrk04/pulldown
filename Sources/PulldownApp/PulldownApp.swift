import SwiftUI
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

struct PulldownApp: App {
    var body: some Scene {
        WindowGroup("Pulldown") {
            Text("Pulldown")
                .frame(minWidth: 900, minHeight: 600)
        }
    }
}
