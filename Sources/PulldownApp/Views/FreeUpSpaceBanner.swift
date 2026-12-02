import SwiftUI
import PulldownAppCore
import PulldownCore

/// The banners above the grid: an interrupted/stopped import, and items safe to delete.
struct LibraryBanners: View {
    let model: AppModel
    let ui: UIState

    var body: some View {
        VStack(spacing: 0) {
            if let text = model.bannerText, text != ui.dismissedBanner {
                ImportStoppedBanner(text: text) { ui.dismissedBanner = text }
            }
            if let text = model.eligibleBannerText {
                FreeUpSpaceBanner(text: text, disabled: ui.isDeleting) { ui.requestFreeUp(model) }
            }
        }
    }
}

/// "Import stopped: …" in an orange-tinted strip with a close button.
struct ImportStoppedBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.15))
    }
}

/// "<N> items (<size>) on this iPhone are safely in your library." plus "Free Up Space…".
struct FreeUpSpaceBanner: View {
    let text: String
    let disabled: Bool
    let freeUp: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Free Up Space…", action: freeUp)
                .disabled(disabled)
                .accessibilityLabel("Free Up Space")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
    }
}

/// The deletion in progress, then its result.
struct FreeUpResultSheet: View {
    let ui: UIState

    var body: some View {
        Group {
            if let result = ui.deletionResult {
                resultView(result)
            } else {
                ProgressView("Deleting from iPhone…")
                    .padding(20)
                    .accessibilityLabel("Deleting from iPhone")
            }
        }
        .frame(width: 440)
        .interactiveDismissDisabled(ui.isDeleting)
    }

    private func resultView(_ result: DeletionResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Deleted \(itemCountText(result.deleted.count))", systemImage: "trash")
                .font(.headline)
            if !result.deleted.isEmpty {
                Text("They stay in Recently Deleted on the iPhone for 30 days before the space is freed.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            list("Changed in the library, not deleted", result.mismatched.map(\.catalogItem.fileName))
            list("Missing from the library, not deleted", result.missing.map(\.catalogItem.fileName))
            list("Failed", result.failed.map { "\($0.0.catalogItem.fileName): \($0.1)" })
            HStack {
                Spacer()
                Button("Done") { ui.closeFreeUpResult() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private func list(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            DisclosureGroup("\(title) (\(names.count))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                            Text(name)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
        }
    }
}
