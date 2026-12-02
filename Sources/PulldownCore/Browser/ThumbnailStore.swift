import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes a JPEG thumbnail of the media file at `from` to `to`, no larger than `maxPixel`
/// on its longest side.
public protocol ThumbnailGenerating: Sendable {
    func generate(from: URL, to: URL, maxPixel: Int) async throws
}

/// ImageIO for stills, AVFoundation for videos.
public struct SystemThumbnailGenerator: ThumbnailGenerating {
    public init() {}

    public func generate(from: URL, to: URL, maxPixel: Int) async throws {
        let image: CGImage
        if let still = Self.imageThumbnail(from, maxPixel: maxPixel) {
            image = still
        } else {
            image = try await Self.videoThumbnail(from, maxPixel: maxPixel)
        }
        try Self.writeJPEG(image, to: to)
    }

    private static func imageThumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    private static func videoThumbnail(_ url: URL, maxPixel: Int) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        do {
            return try await generator.image(at: .zero).image
        } catch {
            throw MediaError.undecodable
        }
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { throw MediaError.undecodable }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw MediaError.undecodable }
    }
}

/// On-disk thumbnail cache at `thumbs/<sha.prefix(2)>/<sha>.jpg`. Concurrent requests for
/// the same file share one generation; failures are not cached.
public actor ThumbnailStore {
    public static let maxPixel = 480

    private let thumbsURL: URL
    private let generator: any ThumbnailGenerating
    private var inFlight: [String: Task<URL, Error>] = [:]

    public init(library: Library, generator: any ThumbnailGenerating = SystemThumbnailGenerator()) {
        self.thumbsURL = library.thumbsURL
        self.generator = generator
    }

    /// The cached thumbnail, if it has already been generated.
    public nonisolated func cachedURL(for item: LibraryItem) -> URL? {
        guard let url = finalURL(sha: item.record.sha256) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The thumbnail for `item`, generating it from `item.fileURL` if not cached.
    /// For a Live pair this is the still.
    public func thumbnail(for item: LibraryItem) async throws -> URL {
        if let cached = cachedURL(for: item) { return cached }
        let sha = item.record.sha256
        guard LibraryPath.isValidSHA256(sha) else { throw MediaError.undecodable }
        if let task = inFlight[sha] { return try await task.value }

        let source = item.fileURL
        let task = Task<URL, Error> { try await self.produce(sha: sha, from: source) }
        inFlight[sha] = task
        return try await task.value
    }

    private func produce(sha: String, from source: URL) async throws -> URL {
        defer { inFlight[sha] = nil }
        guard let final = finalURL(sha: sha) else { throw MediaError.undecodable }
        let dir = final.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)

        do {
            try await generator.generate(from: source, to: temp, maxPixel: Self.maxPixel)
            if fm.fileExists(atPath: final.path) {
                try? fm.removeItem(at: temp)
                return final
            }
            do {
                try fm.moveItem(at: temp, to: final)
            } catch where fm.fileExists(atPath: final.path) {
                try? fm.removeItem(at: temp)
            }
            return final
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// nil for anything but a 64-character lowercase hex sha256, so it can't escape `thumbs/`.
    private nonisolated func finalURL(sha: String) -> URL? {
        guard LibraryPath.isValidSHA256(sha) else { return nil }
        return thumbsURL
            .appendingPathComponent(String(sha.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(sha).jpg", isDirectory: false)
    }
}
