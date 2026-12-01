import AppKit
import ImageIO
import Observation
import SwiftUI
import PulldownCore
// SwiftUI also exports a `LibraryItem` (Xcode library previews); this one wins.
import struct PulldownCore.LibraryItem

/// One decoded thumbnail. Each cell observes only its own box, so a finished load
/// redraws one cell instead of the whole grid.
@MainActor
@Observable
final class ThumbnailBox {
    var image: CGImage?
}

/// Decoded thumbnails by item id, bounded so a long scroll does not keep every image.
@MainActor
final class ThumbnailImageCache {
    private let boxes = NSCache<NSNumber, ThumbnailBox>()
    private var generated = 0
    private var generateStart: Date?
    private var shown = 0

    init() {
        boxes.countLimit = 800
    }

    func box(for id: Int64) -> ThumbnailBox {
        let key = NSNumber(value: id)
        if let box = boxes.object(forKey: key) { return box }
        let box = ThumbnailBox()
        boxes.setObject(box, forKey: key)
        return box
    }

    /// Fills `box` for `item`: the cached file if present, else generates it first.
    /// Decoding happens off the main thread.
    func load(_ item: LibraryItem, into box: ThumbnailBox, store: ThumbnailStore) async {
        guard box.image == nil else { return }
        let url: URL
        if let cached = store.cachedURL(for: item) {
            url = cached
        } else {
            let start = Date()
            guard let made = try? await store.thumbnail(for: item) else { return }
            noteGenerated(since: start)
            url = made
        }
        guard !Task.isCancelled else { return }
        let decoded = await Task.detached(priority: .userInitiated) { DecodedImage(url: url) }.value
        box.image = decoded?.image
        if decoded != nil { noteShown() }
    }

    private func noteShown() {
        shown += 1
        if shown == 1 || shown == 100 {
            verifyLog("thumbnails: \(shown) shown at \(millisSinceLaunch()) ms after launch")
        }
    }

    private func noteGenerated(since start: Date) {
        if generateStart == nil { generateStart = start }
        generated += 1
        if generated == 10 || generated % 50 == 0, let first = generateStart {
            let seconds = Date().timeIntervalSince(first)
            let rate = Double(generated) / max(seconds, 0.001)
            verifyLog(String(format: "thumbnails: %d generated in %.0f ms (%.0f/s)", generated, seconds * 1000, rate))
        }
    }
}

/// A fully decoded CGImage, so the main thread never decodes JPEG data while drawing.
private struct DecodedImage: @unchecked Sendable {
    let image: CGImage

    init?(url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(
                src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        self.image = image
    }
}

/// A square grid cell: thumbnail (or placeholder), badges, selection ring and hover.
struct ThumbnailCell: View {
    let item: LibraryItem
    let box: ThumbnailBox
    let store: ThumbnailStore?
    let cache: ThumbnailImageCache
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fill)
            .overlay { content }
            .overlay(alignment: .bottomTrailing) { durationBadge }
            .overlay(alignment: .topLeading) { liveBadge }
            .overlay {
                if isHovered { Rectangle().fill(.primary.opacity(0.08)) }
            }
            .clipped()
            .overlay {
                if isSelected {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .task(id: item.id) {
                guard let store else { return }
                await cache.load(item, into: box, store: store)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityText(item))
            .accessibilityAddTraits(isSelected ? [.isImage, .isSelected] : .isImage)
    }

    @ViewBuilder
    private var content: some View {
        if let image = box.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
        }
    }

    @ViewBuilder
    private var durationBadge: some View {
        if [.video, .livePhotoVideo].contains(item.record.mediaKind), let seconds = item.record.durationSeconds {
            Text(Self.duration(seconds))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.regularMaterial, in: Capsule())
                .padding(4)
        }
    }

    @ViewBuilder
    private var liveBadge: some View {
        if item.record.mediaKind == .livePhotoStill {
            Image(systemName: "livephoto")
                .font(.caption.weight(.semibold))
                .padding(4)
                .background(.regularMaterial, in: Circle())
                .padding(4)
        }
    }

    /// "m:ss", rounded down to whole seconds.
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func kindName(_ kind: MediaKind) -> String {
        switch kind {
        case .video, .livePhotoVideo: return "Video"
        case .livePhotoStill: return "Live Photo"
        case .photo, .other: return "Photo"
        }
    }

    static func accessibilityText(_ item: LibraryItem) -> String {
        "\(kindName(item.record.mediaKind)), \(dateFormatter.string(from: item.record.captureDate))"
    }
}
