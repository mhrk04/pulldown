import Foundation

public enum LocationResolution: Equatable, Sendable {
    case none
    case available(URL)
    case unavailable(volumeName: String, path: String)
}

/// Persists the library location as a bookmark in UserDefaults so it survives
/// moves and can report which drive is missing when it is unplugged.
public struct LibraryLocationStore: Sendable {
    static let bookmarkKey = "libraryBookmark"
    static let pathKey = "libraryPath"
    static let volumeNameKey = "libraryVolumeName"

    // UserDefaults is thread-safe but not marked Sendable.
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func save(_ url: URL) throws {
        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(options: [.withSecurityScope],
                                            includingResourceValuesForKeys: [.volumeNameKey],
                                            relativeTo: nil)
        } catch {
            // Unsigned / non-sandboxed processes may reject security-scoped bookmarks.
            bookmark = try url.bookmarkData(options: [],
                                            includingResourceValuesForKeys: [.volumeNameKey],
                                            relativeTo: nil)
        }
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.set(url.path, forKey: Self.pathKey)
        defaults.set(Self.volumeName(for: url), forKey: Self.volumeNameKey)
    }

    public func resolve() -> LocationResolution {
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else { return .none }
        let storedPath = defaults.string(forKey: Self.pathKey) ?? ""
        let storedVolume = defaults.string(forKey: Self.volumeNameKey)
            ?? Self.fallbackVolumeName(forPath: storedPath)
        let unavailable = LocationResolution.unavailable(volumeName: storedVolume, path: storedPath)

        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            do {
                url = try URL(resolvingBookmarkData: bookmark, options: [],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch {
                return unavailable
            }
        }
        // Access is held for the app's lifetime; intentionally never stopped.
        _ = url.startAccessingSecurityScopedResource()

        guard FileManager.default.fileExists(atPath: url.path) else { return unavailable }
        if stale || url.standardizedFileURL.path != URL(fileURLWithPath: storedPath).standardizedFileURL.path {
            try? save(url)
        }
        return .available(url)
    }

    static func volumeName(for url: URL) -> String {
        if let name = try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName, !name.isEmpty {
            return name
        }
        return fallbackVolumeName(forPath: url.path)
    }

    static func fallbackVolumeName(forPath path: String) -> String {
        let parts = URL(fileURLWithPath: path).pathComponents
        if parts.count > 2, parts[1] == "Volumes" { return parts[2] }
        return "this Mac"
    }
}
