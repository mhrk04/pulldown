import AppKit
import AVKit
import Observation
import SwiftUI
import PulldownCore
// SwiftUI also exports a `LibraryItem` (Xcode library previews); this one wins.
import struct PulldownCore.LibraryItem

/// What the detail sheet shows for one item. Lives on `UIState` while the sheet is open,
/// so the loaded image and player survive view updates.
@MainActor
@Observable
final class DetailState: Identifiable {
    let item: LibraryItem
    let detail: ItemDetail?
    let image: NSImage?
    private(set) var player: AVPlayer?
    private(set) var playingLive = false

    nonisolated var id: Int64 { item.id }

    var isVideo: Bool { [.video, .livePhotoVideo].contains(item.record.mediaKind) }
    var hasLiveVideo: Bool { item.record.mediaKind == .livePhotoStill && detail?.videoURL != nil }

    init(item: LibraryItem, detail: ItemDetail?) {
        self.item = item
        self.detail = detail
        let video = [.video, .livePhotoVideo].contains(item.record.mediaKind)
        image = video ? nil : NSImage(contentsOf: item.fileURL)
        player = video ? AVPlayer(url: item.fileURL) : nil
    }

    func playLive() {
        guard let url = detail?.videoURL else { return }
        let live = AVPlayer(url: url)
        player = live
        playingLive = true
        live.play()
    }

    func showStill() {
        player?.pause()
        player = nil
        playingLive = false
    }

    func stop() {
        player?.pause()
    }
}

/// Full-size photo or video with a metadata column. Esc or Close dismisses it.
struct DetailView: View {
    let state: DetailState
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            media
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background.secondary)
            Divider()
            metadata
                .frame(width: 280)
        }
        .frame(minWidth: 860, idealWidth: 1000, minHeight: 560, idealHeight: 680)
        .onDisappear { state.stop() }
    }

    @ViewBuilder
    private var media: some View {
        if let player = state.player {
            VideoPlayer(player: player)
        } else if let image = state.image {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .padding()
                .accessibilityLabel(ThumbnailCell.accessibilityText(state.item))
        } else {
            ContentUnavailableView(
                "Can't Show This File", systemImage: "exclamationmark.triangle",
                description: Text("The file may be missing or in a format this Mac can't open."))
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(ThumbnailCell.kindName(state.item.record.mediaKind), systemImage: symbol)
                    .font(.headline)
                Spacer()
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }

            Text(state.item.record.originalFilename)
                .font(.title3)
                .textSelection(.enabled)
                .lineLimit(2)

            if let d = state.detail {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    row("Date", d.dateText)
                    row("Size", d.sizeText)
                    row("Dimensions", d.dimensionsText)
                    if let camera = d.camera { row("Camera", camera) }
                    if let device = d.deviceName { row("Device", device) }
                    if let session = d.sessionLabel { row("Import", session) }
                }
                .font(.callout)
            }

            if state.hasLiveVideo {
                if state.playingLive {
                    Button("Show Still", systemImage: "photo") { state.showStill() }
                } else {
                    Button("Play Live", systemImage: "livephoto.play") { state.playLive() }
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([state.item.fileURL])
                }
                Button("Open With Default App", systemImage: "arrow.up.forward.app") {
                    NSWorkspace.shared.open(state.item.fileURL)
                }
            }
        }
        .padding()
    }

    private var symbol: String {
        switch state.item.record.mediaKind {
        case .video, .livePhotoVideo: return "video"
        case .livePhotoStill: return "livephoto"
        case .photo, .other: return "photo"
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}
