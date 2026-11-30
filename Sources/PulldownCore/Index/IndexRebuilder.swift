import Foundation
import UniformTypeIdentifiers

/// What a rebuild did.
public struct RebuildReport: Sendable, Equatable {
    /// Items restored from `imported` manifest lines whose file is still on disk.
    public var restoredFromManifest: Int
    /// Files found under `Originals/` with no manifest line, hashed and added.
    public var addedFromDisk: Int
    /// Manifest lines that could not be decoded.
    public var skippedManifestLines: Int
    /// `imported` manifest lines whose file is gone.
    public var missingFiles: Int

    public init(restoredFromManifest: Int, addedFromDisk: Int, skippedManifestLines: Int, missingFiles: Int) {
        self.restoredFromManifest = restoredFromManifest
        self.addedFromDisk = addedFromDisk
        self.skippedManifestLines = skippedManifestLines
        self.missingFiles = missingFiles
    }
}

/// Recreates the index from `manifest.jsonl` plus a walk of `Originals/`.
public struct IndexRebuilder: Sendable {
    public init() {}

    public func rebuild(_ library: Library, inspector: any MediaInspecting) async throws -> RebuildReport {
        let index = library.index
        try index.resetAll()

        let (entries, skipped) = try Manifest.read(url: library.manifestURL)
        var report = RebuildReport(
            restoredFromManifest: 0, addedFromDisk: 0, skippedManifestLines: skipped, missingFiles: 0)
        var indexedPaths = Set<String>()

        try index.transaction {
            var keys = Set<String>()
            var devices: [String: DeviceRecord] = [:]
            let fm = FileManager.default

            for entry in entries {
                switch entry {
                case .session(let s):
                    if try index.session(id: s.id) != nil {
                        try index.updateSession(s)
                    } else {
                        try index.insertSession(s)
                    }

                case .imported(var r):
                    if let key = r.deviceFileKey, keys.contains(key) { continue }
                    let path = library.root.appendingPathComponent(r.relativePath).path
                    guard fm.fileExists(atPath: path) else {
                        report.missingFiles += 1
                        continue
                    }
                    r.id = nil
                    try index.insertItem(r)
                    if let key = r.deviceFileKey { keys.insert(key) }
                    indexedPaths.insert(r.relativePath)
                    report.restoredFromManifest += 1
                    if let id = r.sourceDeviceID {
                        let name = r.sourceDeviceName ?? devices[id]?.name ?? id
                        let firstSeen = min(devices[id]?.firstSeen ?? r.importedAt, r.importedAt)
                        devices[id] = DeviceRecord(id: id, name: name, firstSeen: firstSeen)
                    }

                case .deleted(let key, _, let at):
                    let ids = try index.items(deviceFileKeys: [key]).compactMap(\.id)
                    try index.markDeleted(itemIDs: ids, at: at)
                }
            }

            for device in devices.values {
                try index.upsertDevice(device)
            }
        }

        report.addedFromDisk = try await addUnindexedFiles(
            library, inspector: inspector, indexedPaths: indexedPaths)
        return report
    }

    /// Hashes, inspects and inserts every decodable file under `Originals/` not in `indexedPaths`.
    /// Returns how many were added.
    private func addUnindexedFiles(
        _ library: Library, inspector: any MediaInspecting, indexedPaths: Set<String>
    ) async throws -> Int {
        let fm = FileManager.default
        let originals = library.originalsURL.resolvingSymlinksInPath().standardizedFileURL
        let prefix = originals.path.hasSuffix("/") ? originals.path : originals.path + "/"
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]

        var files: [URL] = []
        if let walker = fm.enumerator(at: originals, includingPropertiesForKeys: keys,
                                      options: [.skipsHiddenFiles]) {
            while let url = walker.nextObject() as? URL {
                if url.lastPathComponent.hasPrefix(".") { continue }
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
                files.append(url)
            }
        }

        let now = Date()
        var added = 0
        for url in files {
            let full = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard full.hasPrefix(prefix) else { continue }
            let relativePath = "Originals/" + full.dropFirst(prefix.count)
            if indexedPaths.contains(relativePath) { continue }

            guard let info = try? await inspector.inspect(url) else { continue }
            let hash = try sha256(of: url)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let record = ItemRecord(
                id: nil,
                relativePath: relativePath,
                originalFilename: url.lastPathComponent,
                sizeBytes: Int64(values.fileSize ?? 0),
                sha256: hash,
                mediaKind: info.kind,
                uti: UTType(filenameExtension: url.pathExtension)?.identifier ?? "public.data",
                captureDate: info.captureDate ?? values.contentModificationDate ?? now,
                width: info.width,
                height: info.height,
                durationSeconds: info.durationSeconds,
                cameraMake: info.cameraMake,
                cameraModel: info.cameraModel,
                latitude: info.latitude,
                longitude: info.longitude,
                livePairKey: nil,
                sourceDeviceID: nil,
                sourceDeviceName: nil,
                deviceFileKey: nil,
                importSessionID: nil,
                importedAt: now,
                verifiedAt: now,
                deletedFromDeviceAt: nil
            )
            try library.index.insertItem(record)
            added += 1
        }
        return added
    }
}
