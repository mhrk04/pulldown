import AVFoundation
import Foundation
import ImageIO

public enum MediaKind: String, Sendable, Codable {
    case photo
    case video
    case livePhotoStill = "live_photo_still"
    case livePhotoVideo = "live_photo_video"
    case other
}

public struct MediaInfo: Sendable, Equatable {
    public var kind: MediaKind
    public var captureDate: Date?
    public var width: Int?
    public var height: Int?
    public var durationSeconds: Double?
    public var cameraMake: String?
    public var cameraModel: String?
    public var latitude: Double?
    public var longitude: Double?

    public init(
        kind: MediaKind,
        captureDate: Date? = nil,
        width: Int? = nil,
        height: Int? = nil,
        durationSeconds: Double? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.kind = kind
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum MediaError: Error, Equatable {
    case undecodable
}

public protocol MediaInspecting: Sendable {
    func inspect(_ url: URL) async throws -> MediaInfo
}

/// Decodes a file as an image (ImageIO) or a movie (AVFoundation).
/// Returns `.photo` or `.video`; Live Photo kinds are assigned later.
public struct MediaInspector: MediaInspecting {
    public init() {}

    public func inspect(_ url: URL) async throws -> MediaInfo {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw MediaError.undecodable }
        if let info = inspectImage(url) { return info }
        if let info = await inspectMovie(url) { return info }
        throw MediaError.undecodable
    }

    // MARK: - Images

    private func inspectImage(_ url: URL) -> MediaInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        else { return nil }
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        let dateString = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (tiff[kCGImagePropertyTIFFDateTime] as? String)
        let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
        let date = dateString.flatMap { Self.parseExifDate($0, offset: offset) }

        return MediaInfo(
            kind: .photo,
            captureDate: date,
            width: width,
            height: height,
            cameraMake: tiff[kCGImagePropertyTIFFMake] as? String,
            cameraModel: tiff[kCGImagePropertyTIFFModel] as? String,
            latitude: Self.coordinate(gps, value: kCGImagePropertyGPSLatitude,
                                      ref: kCGImagePropertyGPSLatitudeRef, negative: "S"),
            longitude: Self.coordinate(gps, value: kCGImagePropertyGPSLongitude,
                                       ref: kCGImagePropertyGPSLongitudeRef, negative: "W")
        )
    }

    /// Parses `yyyy:MM:dd HH:mm:ss` in the EXIF offset zone if given, else the local zone.
    static func parseExifDate(_ s: String, offset: String?) -> Date? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        fmt.timeZone = offset.flatMap(timeZone(fromOffset:)) ?? TimeZone.current
        return fmt.date(from: s.trimmingCharacters(in: .whitespaces))
    }

    /// `"+05:30"` / `"-08:00"` → a fixed-offset zone.
    static func timeZone(fromOffset s: String) -> TimeZone? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count == 6, let sign = t.first, sign == "+" || sign == "-" else { return nil }
        let parts = t.dropFirst().split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        let seconds = (h * 3600 + m * 60) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    private static func coordinate(
        _ gps: [CFString: Any], value: CFString, ref: CFString, negative: String
    ) -> Double? {
        guard let v = (gps[value] as? NSNumber)?.doubleValue else { return nil }
        let r = (gps[ref] as? String)?.uppercased()
        return r == negative ? -abs(v) : v
    }

    // MARK: - Movies

    private func inspectMovie(_ url: URL) async -> MediaInfo? {
        let asset = AVURLAsset(url: url)
        guard let (duration, tracks) = try? await asset.load(.duration, .tracks) else { return nil }
        guard let video = tracks.first(where: { $0.mediaType == .video }) else { return nil }

        var width: Int?
        var height: Int?
        if let (natural, transform) = try? await video.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: natural).applying(transform)
            width = Int(abs(r.width).rounded())
            height = Int(abs(r.height).rounded())
        }

        var date: Date?
        if let item = try? await asset.load(.creationDate) {
            date = try? await item.load(.dateValue)
        }

        let seconds = duration.seconds
        return MediaInfo(
            kind: .video,
            captureDate: date,
            width: width,
            height: height,
            durationSeconds: seconds.isFinite ? seconds : nil
        )
    }
}
