import SwiftUI
import PulldownAppCore
import PulldownDevice

/// Device chip, Import and Free Up Space. Search is added by `.searchable` on the root view.
struct ToolbarItems: ToolbarContent {
    let model: AppModel
    let ui: UIState

    var body: some ToolbarContent {
        ToolbarItem(placement: .status) {
            Label {
                Text(model.deviceStatusText)
            } icon: {
                Image(systemName: "iphone").foregroundStyle(chipColor)
            }
            .labelStyle(.titleAndIcon)
            .help(model.deviceStatusText)
            .accessibilityElement(children: .combine)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                ui.openImport(model)
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(!model.canImport)
            .help("Import from iPhone (⌘I)")
        }
        if let eligible = model.eligible, !eligible.items.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    ui.requestFreeUp(model)
                } label: {
                    Label("Free Up Space", systemImage: "trash")
                }
                .disabled(model.importState.isRunning || ui.isDeleting)
                .help("Delete items from the iPhone that are safely in your library")
            }
        }
    }

    private var chipColor: Color {
        switch model.deviceState {
        case .ready: return .green
        case .needsUnlockAndTrust: return .orange
        case .accessDenied: return .red
        case .noDevice, .loadingCatalog: return .secondary
        }
    }
}
