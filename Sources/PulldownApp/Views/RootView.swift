import SwiftUI
import PulldownAppCore
import PulldownCore

/// The main window: sidebar, content area, toolbar, search and window-level alerts.
struct RootView: View {
    @Bindable var model: AppModel
    @Bindable var ui: UIState

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            ContentArea(model: model, ui: ui)
        }
        .navigationTitle("Pulldown")
        .toolbar { ToolbarItems(model: model, ui: ui) }
        .sheet(isPresented: $ui.importSheetShown, onDismiss: { ui.closeImport(model) }) {
            ImportFlowSheet(model: model, ui: ui)
        }
        .confirmationDialog(
            "Free Up Space", isPresented: freeUpDialogShown, titleVisibility: .visible,
            presenting: ui.pendingFreeUp
        ) { pending in
            Button("Delete from iPhone", role: .destructive) {
                Task { await ui.confirmFreeUp(pending, model: model) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
        .sheet(isPresented: freeUpSheetShown) {
            FreeUpResultSheet(ui: ui)
        }
        .searchable(text: $model.searchText, placement: .toolbar)
        .alert("Pulldown", isPresented: errorShown, presenting: ui.errorMessage) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
        .alert("Rebuild Index?", isPresented: $ui.confirmRebuild) {
            Button("Rebuild") { rebuild() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pulldown will re-read the manifest and the Originals folder to rebuild its index. Your photos and videos are not changed.")
        }
        .alert("Index Rebuilt", isPresented: reportShown, presenting: ui.rebuildReport) { _ in
            Button("OK") {}
        } message: { report in
            Text("""
                Restored from manifest: \(report.restoredFromManifest)
                Added from Originals: \(report.addedFromDisk)
                Unreadable manifest lines skipped: \(report.skippedManifestLines)
                Missing files: \(report.missingFiles)
                """)
        }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { ui.errorMessage != nil }, set: { if !$0 { ui.errorMessage = nil } })
    }

    private var freeUpDialogShown: Binding<Bool> {
        Binding(get: { ui.pendingFreeUp != nil }, set: { if !$0 { ui.pendingFreeUp = nil } })
    }
    private var freeUpSheetShown: Binding<Bool> {
        Binding(get: { ui.freeUpSheetShown }, set: { if !$0, !ui.isDeleting { ui.closeFreeUpResult() } })
    }
    private var reportShown: Binding<Bool> {
        Binding(get: { ui.rebuildReport != nil }, set: { if !$0 { ui.rebuildReport = nil } })
    }

    private func rebuild() {
        ui.isRebuilding = true
        Task {
            defer { ui.isRebuilding = false }
            do {
                ui.rebuildReport = try await model.rebuildIndex()
            } catch {
                ui.errorMessage = "Could not rebuild the index: \(error.localizedDescription)"
            }
        }
    }
}

/// The detail column. Shows an empty state, or the library contents.
private struct ContentArea: View {
    let model: AppModel
    let ui: UIState

    var body: some View {
        switch model.libraryState {
        case .notChosen:
            NoLibraryView { LibraryPicker.choose(model: model, ui: ui) }
        case .unavailable(let volumeName):
            LibraryUnavailableView(volumeName: volumeName)
        case .ready:
            VStack(spacing: 0) {
                LibraryBanners(model: model, ui: ui)
                readyContent.frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        let search = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.sections.isEmpty {
            GridView(model: model, ui: ui)
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if (model.counts?.all ?? 0) == 0 {
            EmptyLibraryView()
        } else {
            NoItemsInFilterView()
        }
    }
}
