import Foundation

/// Free space on the volume holding a URL.
public protocol VolumeSpace: Sendable {
    func availableBytes(at url: URL) throws -> Int64
}

public enum VolumeSpaceError: Error, Equatable {
    case unavailable
}

/// Reads `volumeAvailableCapacityForImportantUsage` from the file system.
public struct SystemVolumeSpace: VolumeSpace {
    public init() {}

    public func availableBytes(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values.volumeAvailableCapacityForImportantUsage else {
            throw VolumeSpaceError.unavailable
        }
        return bytes
    }
}
