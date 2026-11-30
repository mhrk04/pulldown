import SwiftUI
import PulldownAppCore
import PulldownDevice

/// Device chip, Import and Free Up Space. Search is added by `.searchable` on the root view.
struct ToolbarItems: ToolbarContent {
    let model: AppModel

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
                // TODO(Task 6.4): present the import sheet instead of only preparing the plan.
                Task { await model.preparePlan() }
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
                    // TODO(Task 6.4): show the Free Up Space confirmation dialog.
                } label: {
                    Label("Free Up Space", systemImage: "trash")
                }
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
