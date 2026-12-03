import SwiftUI

/// No library folder has been chosen yet.
struct NoLibraryView: View {
    let choose: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Choose a Library Folder", systemImage: "folder.badge.plus")
        } description: {
            Text("Pick any folder on your Mac or an external drive. Pulldown will create a “Pulldown Library” folder there.")
        } actions: {
            Button("Choose Library Folder…", action: choose)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The saved library is on a drive that is not mounted.
struct LibraryUnavailableView: View {
    let volumeName: String

    var body: some View {
        ContentUnavailableView {
            Label("Library drive not connected", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text("Connect \"\(volumeName)\" to browse your library.")
        }
    }
}

/// The library exists but holds nothing yet.
struct EmptyLibraryView: View {
    var body: some View {
        ContentUnavailableView(
            "Connect your iPhone and press Import",
            systemImage: "iphone",
            description: Text("Photos and videos you import appear here."))
    }
}

/// The library has items, but none match the selected sidebar row.
struct NoItemsInFilterView: View {
    var body: some View {
        ContentUnavailableView("No Items", systemImage: "photo.on.rectangle")
    }
}
