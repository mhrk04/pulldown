import Foundation
import os
import UniformTypeIdentifiers

/// Copies the items of an `ImportPlan` from a `PhotoSource` into a `Library`.
///
/// Per item: download into a private dir in `incoming/` → fsync → read-back sha256 →
/// decode → atomic rename into Originals (or reuse an identical file) → one DB
/// transaction (item row + session counters) → manifest append. The incoming dir is
/// removed on every exit path, and `incoming/` is emptied when a run starts.
///
/// An item with sidecars (Live Photo video, edit file) is imported as one group, all or
/// nothing (see `importGroup`). Sidecar rows use the keys from `sidecarKeys(stillKey:sidecars:)`.
/// Groups skip the index-wide sha dedup; identical files already at the group's names are reused.
///
/// Items that turn out to be iCloud-only are recorded in the index's skipped list so the
/// next plan reports them separately; a later successful import clears the record.
public actor ImportExecutor {
    private let library: Library
    private let source: any PhotoSource
    private let inspector: any MediaInspecting
    private let now: @Sendable () -> Date
    private let cancelFlag = OSAllocatedUnfairLock(initialState: false)

    public init(
        library: Library, source: any PhotoSource,
        inspector: any MediaInspecting = MediaInspector(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.library = library
        self.source = source
        self.inspector = inspector
        self.now = now
    }

    /// Stops the run before the next item starts.
    public func cancel() { requestCancel() }

    /// Same as `cancel()`, callable synchronously from any context (e.g. a progress callback).
    public nonisolated func requestCancel() {
        cancelFlag.withLock { $0 = true }
    }

    private var isCancelled: Bool { cancelFlag.withLock { $0 } }

    /// What happened to one item.
    private enum Outcome {
        case copied(bytes: Int64)
        case deduplicated
        case notOnDevice
        case failed(String)
        /// The device disconnected or the drive failed: stop the session.
        case stop
    }

    public func run(
        _ plan: ImportPlan, progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async -> ImportSessionResult {
        Self.emptyDirectory(library.incomingURL)
        let startedAt = now()
        var session = SessionRecord(
            id: UUID().uuidString, deviceID: plan.deviceID, startedAt: startedAt, finishedAt: nil,
            status: .running, copied: 0, deduplicated: 0, skippedExisting: plan.alreadyInLibrary,
            skippedICloud: 0, failed: 0, bytes: 0, convertedByDevice: false)
        var notOnDevice: [CatalogItem] = []
        var failed: [(item: CatalogItem, reason: String)] = []

        do {
            try library.index.upsertDevice(
                DeviceRecord(id: plan.deviceID, name: plan.deviceName, firstSeen: startedAt))
            try library.index.insertSession(session)
            try library.manifest.append(.session(session))
        } catch {
            session.status = .interrupted
            return finish(session, notOnDevice: notOnDevice, failed: failed)
        }

        // Retries of earlier iCloud-only items join the totals only when they are attempted.
        let retryKeys = Set(plan.notOnDevice.map { deviceFileKey(deviceID: plan.deviceID, item: $0) })
        let isRetry: (CatalogItem) -> Bool = {
            retryKeys.contains(deviceFileKey(deviceID: plan.deviceID, item: $0))
        }
        let firstPass = plan.selected.filter { !isRetry($0) }
        var totalItems = firstPass.count
        var totalBytes = firstPass.reduce(Int64(0)) { $0 + $1.totalSize }
        var completedItems = 0
        var completedBytes: Int64 = 0
        let clock = ContinuousClock()
        let start = clock.now
        var status: SessionStatus = .completed

        for item in plan.selected {
            if isCancelled {
                status = .cancelled
                break
            }
            if isRetry(item) {
                totalItems += 1
                totalBytes += item.totalSize
            }
            let outcome = item.sidecars.isEmpty
                ? await importOne(item, plan: plan, session: &session)
                : await importGroup(item, plan: plan, session: &session)
            switch outcome {
            case .copied, .deduplicated:
                break
            case .notOnDevice:
                notOnDevice.append(item)
                session.skippedICloud += 1
                persistCounters(session)
                try? library.index.recordSkipped(
                    deviceID: plan.deviceID, key: deviceFileKey(deviceID: plan.deviceID, item: item),
                    reason: Self.notOnDeviceReason, at: now())
            case .failed(let reason):
                failed.append((item: item, reason: reason))
                session.failed += 1
                persistCounters(session)
            case .stop:
                status = .interrupted
            }
            if status == .interrupted { break }

            completedItems += 1
            completedBytes += item.totalSize
            let elapsed = max(Self.seconds(clock.now - start), 0.001)
            let speed = max(Double(completedBytes) / elapsed, Double.leastNonzeroMagnitude)
            let remaining = max(totalBytes - completedBytes, 0)
            progress(ImportProgress(
                completedItems: completedItems, totalItems: totalItems,
                completedBytes: completedBytes, totalBytes: totalBytes,
                bytesPerSecond: speed, estimatedSecondsRemaining: Double(remaining) / speed))
        }

        session.status = status
        return finish(session, notOnDevice: notOnDevice, failed: failed)
    }

    // MARK: - Per item

    private func importOne(
        _ item: CatalogItem, plan: ImportPlan, session: inout SessionRecord
    ) async -> Outcome {
        let fm = FileManager.default
        let tmpDir = library.incomingURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmpDir) }
        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        } catch {
            return .stop
        }

        // a. Download.
        let downloaded: URL
        do {
            downloaded = try await source.download(item, into: tmpDir)
        } catch SourceError.notOnDevice {
            return .notOnDevice
        } catch SourceError.disconnected {
            return .stop
        } catch {
            return .failed(String(describing: error))
        }

        // b. Zero bytes means the device has no local copy.
        let size: Int64
        do {
            let attrs = try fm.attributesOfItem(atPath: downloaded.path)
            size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        } catch {
            return .stop
        }
        if size == 0 { return .notOnDevice }

        // c, d. fsync, then hash a read-back from the drive.
        let sha: String
        do {
            let handle = try FileHandle(forWritingTo: downloaded)
            defer { try? handle.close() }
            try handle.synchronize()
            sha = try sha256(of: downloaded)
        } catch {
            return .stop
        }

        // e. Decode.
        let info: MediaInfo
        do {
            info = try await inspector.inspect(downloaded)
        } catch {
            return .failed(String(describing: error))
        }

        // f. Device conversion keeps the downloaded extension.
        let (storedName, converted) = Self.storedName(for: item.fileName, downloaded: downloaded)

        let captureDate = info.captureDate ?? item.creationDate
        let relativePath: String
        let isDedup: Bool
        /// A file this item moved into Originals, removed again if recording fails.
        var placedURL: URL?
        do {
            if let existing = try library.index.firstItem(sha256: sha),
               let existingURL = LibraryPath.url(for: existing.relativePath, in: library.root),
               fm.fileExists(atPath: existingURL.path) {
                // g. Same bytes already in the library (valid path, file still there): point at it.
                relativePath = existing.relativePath
                isDedup = true
            } else {
                // h. Place the file in its month folder.
                let folderPath = FileNamer.folder(for: captureDate, calendar: .current)
                let folder = library.originalsURL.appendingPathComponent(folderPath, isDirectory: true)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = try FileNamer.resolveDestination(
                    fileName: storedName, folder: folder, sha256: sha, hashOf: { try sha256(of: $0) })
                let finalURL: URL
                switch dest {
                case .existingIdentical(let url):
                    finalURL = url
                case .new(let url):
                    try fm.moveItem(at: downloaded, to: url)
                    placedURL = url
                    finalURL = url
                }
                relativePath = "Originals/\(folderPath)/\(finalURL.lastPathComponent)"
                isDedup = false
            }
        } catch {
            return .stop
        }

        // i. Record.
        let kind: MediaKind
        switch (info.kind, item.livePairKey) {
        case (.photo, .some): kind = .livePhotoStill
        case (.video, .some): kind = .livePhotoVideo
        default: kind = info.kind
        }
        // Two catalog items can share a device file key (same name, size and second). The plan
        // records each twin under `<key>#<handle>` (`twinKeys`). If the planned key is somehow
        // taken already, fall back to `<key>#<handle>`, which also blocks deletion of the key.
        let baseKey = deviceFileKey(deviceID: plan.deviceID, item: item)
        let plannedKey = plan.recordKeys[item.handle] ?? baseKey
        let recordKey: String
        do {
            if try library.index.items(deviceFileKeys: [plannedKey]).isEmpty {
                recordKey = plannedKey
            } else {
                recordKey = "\(baseKey)#\(item.handle)"
                if try !library.index.items(deviceFileKeys: [recordKey]).isEmpty {
                    if let placedURL { try? fm.removeItem(at: placedURL) }
                    return .failed("Another item with the same name, size and date is already recorded")
                }
            }
        } catch {
            if let placedURL { try? fm.removeItem(at: placedURL) }
            return .stop
        }

        let stamp = now()
        let record = ItemRecord(
            id: nil, relativePath: relativePath, originalFilename: item.fileName, sizeBytes: size,
            sha256: sha, mediaKind: kind, uti: item.uti, captureDate: captureDate,
            width: info.width, height: info.height, durationSeconds: info.durationSeconds,
            cameraMake: info.cameraMake, cameraModel: info.cameraModel,
            latitude: info.latitude, longitude: info.longitude, livePairKey: item.livePairKey,
            sourceDeviceID: plan.deviceID, sourceDeviceName: plan.deviceName,
            deviceFileKey: recordKey,
            importSessionID: session.id, importedAt: stamp, verifiedAt: stamp,
            deletedFromDeviceAt: nil)

        var updated = session
        if isDedup {
            updated.deduplicated += 1
        } else {
            updated.copied += 1
            updated.bytes += size
        }
        if converted { updated.convertedByDevice = true }

        var saved = record
        do {
            try library.index.transaction {
                saved.id = try library.index.insertItem(record)
                try library.index.updateSession(updated)
                try library.index.clearSkipped(keys: [baseKey])
            }
        } catch {
            // Nothing references the placed file: don't leave it orphaned in Originals.
            if let placedURL { try? fm.removeItem(at: placedURL) }
            return .stop
        }
        do {
            try library.manifest.append(.imported(saved))
        } catch {
            return .stop
        }
        session = updated
        return isDedup ? .deduplicated : .copied(bytes: size)
    }

    // MARK: - Per item with sidecars

    /// A downloaded file, fsynced and hashed from a read-back.
    private struct Fetched {
        let url: URL
        let size: Int64
        let sha: String
    }

    /// Downloads into `dir` (created here), fsyncs, and hashes a read-back. An iCloud-only or
    /// empty result is `.notOnDevice` for the item itself and a failure for a sidecar.
    private func fetch(
        into dir: URL, isSidecar: Bool, _ download: (URL) async throws -> URL
    ) async -> Result<Fetched, OutcomeError> {
        let fm = FileManager.default
        let missing: Outcome = isSidecar ? .failed(Self.sidecarMissingReason) : .notOnDevice
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return .failure(OutcomeError(.stop))
        }
        let url: URL
        do {
            url = try await download(dir)
        } catch SourceError.notOnDevice {
            return .failure(OutcomeError(missing))
        } catch SourceError.disconnected {
            return .failure(OutcomeError(.stop))
        } catch {
            return .failure(OutcomeError(.failed(String(describing: error))))
        }
        let size: Int64
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        } catch {
            return .failure(OutcomeError(.stop))
        }
        if size == 0 { return .failure(OutcomeError(missing)) }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.synchronize()
            return .success(Fetched(url: url, size: size, sha: try sha256(of: url)))
        } catch {
            return .failure(OutcomeError(.stop))
        }
    }

    private struct OutcomeError: Error {
        let outcome: Outcome
        init(_ outcome: Outcome) { self.outcome = outcome }
    }

    /// Imports an item and all its sidecars (Live Photo video, edit file) as one group: every
    /// part must download and verify, the files share one base name in one month folder (a
    /// collision suffix applies to the whole group), and all rows go in one transaction.
    /// Any failure leaves no new file in Originals and no row.
    ///
    /// If the item's own row already exists with the same bytes (a sidecar was added on the
    /// phone after the import, e.g. an edit), only the missing sidecars are added, next to it.
    private func importGroup(
        _ item: CatalogItem, plan: ImportPlan, session: inout SessionRecord
    ) async -> Outcome {
        let fm = FileManager.default
        let tmpDir = library.incomingURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 1. The item itself: download, verify, decode.
        let still: Fetched
        switch await fetch(into: tmpDir.appendingPathComponent("item", isDirectory: true), isSidecar: false, {
            try await self.source.download(item, into: $0)
        }) {
        case .failure(let e): return e.outcome
        case .success(let f): still = f
        }
        let info: MediaInfo
        do {
            info = try await inspector.inspect(still.url)
        } catch {
            return .failed(String(describing: error))
        }

        // 2. Every sidecar: download, verify. A Live video must decode as a movie.
        var files: [Fetched] = []
        var videoInfo: [Int: MediaInfo] = [:]
        for (i, sidecar) in item.sidecars.enumerated() {
            let dir = tmpDir.appendingPathComponent("sidecar-\(i)", isDirectory: true)
            switch await fetch(into: dir, isSidecar: true, {
                try await self.source.downloadSidecar(sidecar, of: item, into: $0)
            }) {
            case .failure(let e): return e.outcome
            case .success(let f):
                if sidecar.kind == .liveVideo {
                    guard let decoded = try? await inspector.inspect(f.url), decoded.kind == .video else {
                        return .failed(Self.liveVideoUndecodableReason)
                    }
                    videoInfo[i] = decoded
                }
                files.append(f)
            }
        }

        // 3. Names: the item's stored name decides the base; each sidecar keeps its extension.
        let (storedName, converted) = Self.storedName(for: item.fileName, downloaded: still.url)
        let (stillBase, stillExt) = FileNamer.split(storedName)
        let sidecarExts: [String?] = zip(item.sidecars, files).map { sidecar, file in
            let downloaded = file.url.pathExtension
            return downloaded.isEmpty ? FileNamer.split(FileNamer.sanitize(sidecar.fileName)).ext : downloaded
        }

        // 4. Keys, and whether the item's own row is already there.
        let baseKey = deviceFileKey(deviceID: plan.deviceID, item: item)
        let plannedKey = plan.recordKeys[item.handle] ?? baseKey
        let stillKey: String
        var existingStill: ItemRecord?
        let keys: [String]
        var missing: [Int]  // indices into `item.sidecars` that need a row
        do {
            if let existing = try library.index.items(deviceFileKeys: [plannedKey]).first {
                if existing.sha256 == still.sha,
                   let url = LibraryPath.url(for: existing.relativePath, in: library.root),
                   fm.fileExists(atPath: url.path) {
                    stillKey = plannedKey
                    existingStill = existing
                } else {
                    // Like a single item: a different file holds the key, so use a twin key,
                    // which also keeps the key from ever being deleted.
                    stillKey = "\(baseKey)#\(item.handle)"
                    if try !library.index.items(deviceFileKeys: [stillKey]).isEmpty {
                        return .failed("Another item with the same name, size and date is already recorded")
                    }
                }
            } else {
                stillKey = plannedKey
            }
            keys = sidecarKeys(stillKey: stillKey, sidecars: item.sidecars)
            let recorded = Set(try library.index.items(deviceFileKeys: Set(keys)).compactMap(\.deviceFileKey))
            if existingStill == nil, !recorded.isEmpty {
                return .failed("A part of this item is already recorded")
            }
            missing = item.sidecars.indices.filter { !recorded.contains(keys[$0]) }
        } catch {
            return .stop
        }
        // Every part is recorded already (a stale plan): nothing to do.
        if existingStill != nil, missing.isEmpty { return .deduplicated }

        // 5. Destinations: all parts share one base name.
        let captureDate = existingStill?.captureDate ?? info.captureDate ?? item.creationDate
        var stillDest: Destination?
        var sidecarDest: [Int: Destination] = [:]
        let folderPath: String
        do {
            if let existing = existingStill {
                folderPath = String((existing.relativePath as NSString).deletingLastPathComponent
                    .dropFirst("Originals/".count))
                let folder = library.originalsURL.appendingPathComponent(folderPath, isDirectory: true)
                let existingName = (existing.relativePath as NSString).lastPathComponent
                let (base, ext) = FileNamer.split(existingName)
                let exts = [ext] + sidecarExts
                guard Self.distinct(exts) else { return .failed(Self.sidecarNameClashReason) }
                let dests = try FileNamer.resolveGroupDestination(
                    base: base, parts: missing.map { (sidecarExts[$0], files[$0].sha) }, folder: folder,
                    hashOf: { try sha256(of: $0) })
                // Next to the existing file, or not at all: no suffix for a partial group.
                for (i, dest) in zip(missing, dests) {
                    let url: URL
                    switch dest { case .new(let u), .existingIdentical(let u): url = u }
                    guard FileNamer.split(url.lastPathComponent).base == base else {
                        return .failed(Self.sidecarNameClashReason)
                    }
                    sidecarDest[i] = dest
                }
            } else {
                guard Self.distinct([stillExt] + sidecarExts) else { return .failed(Self.sidecarNameClashReason) }
                folderPath = FileNamer.folder(for: captureDate, calendar: .current)
                let folder = library.originalsURL.appendingPathComponent(folderPath, isDirectory: true)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let dests = try FileNamer.resolveGroupDestination(
                    base: stillBase,
                    parts: [(stillExt, still.sha)] + item.sidecars.indices.map { (sidecarExts[$0], files[$0].sha) },
                    folder: folder, hashOf: { try sha256(of: $0) })
                stillDest = dests[0]
                for i in item.sidecars.indices { sidecarDest[i] = dests[i + 1] }
            }
        } catch {
            return .stop
        }

        // 6. Move the new files in. Any failure removes what was moved.
        var placed: [URL] = []
        func removePlaced() { for url in placed { try? fm.removeItem(at: url) } }
        func place(_ from: URL, _ dest: Destination) throws -> String {
            switch dest {
            case .existingIdentical(let url):
                return url.lastPathComponent
            case .new(let url):
                try fm.moveItem(at: from, to: url)
                placed.append(url)
                return url.lastPathComponent
            }
        }
        var stillPath = existingStill?.relativePath
        var sidecarPaths: [Int: String] = [:]
        do {
            if let stillDest {
                stillPath = "Originals/\(folderPath)/\(try place(still.url, stillDest))"
            }
            for i in missing {
                guard let dest = sidecarDest[i] else { continue }
                sidecarPaths[i] = "Originals/\(folderPath)/\(try place(files[i].url, dest))"
            }
        } catch {
            removePlaced()
            return .stop
        }
        guard let stillPath else {
            removePlaced()
            return .stop
        }

        // 7. Records.
        let pairKey = existingStill?.livePairKey
            ?? (item.hasLiveVideo ? "live:\(stillKey)" : "group:\(stillKey)")
        let stamp = now()
        var records: [ItemRecord] = []
        if existingStill == nil {
            let kind: MediaKind = item.hasLiveVideo && info.kind == .photo ? .livePhotoStill : info.kind
            records.append(ItemRecord(
                id: nil, relativePath: stillPath, originalFilename: item.fileName, sizeBytes: still.size,
                sha256: still.sha, mediaKind: kind, uti: item.uti, captureDate: captureDate,
                width: info.width, height: info.height, durationSeconds: info.durationSeconds,
                cameraMake: info.cameraMake, cameraModel: info.cameraModel,
                latitude: info.latitude, longitude: info.longitude, livePairKey: pairKey,
                sourceDeviceID: plan.deviceID, sourceDeviceName: plan.deviceName, deviceFileKey: stillKey,
                importSessionID: session.id, importedAt: stamp, verifiedAt: stamp, deletedFromDeviceAt: nil))
        }
        for i in missing {
            guard let path = sidecarPaths[i] else { continue }
            let sidecar = item.sidecars[i]
            let video = videoInfo[i]
            let ext = (path as NSString).pathExtension
            records.append(ItemRecord(
                id: nil, relativePath: path, originalFilename: sidecar.fileName, sizeBytes: files[i].size,
                sha256: files[i].sha, mediaKind: sidecar.kind == .liveVideo ? .livePhotoVideo : .other,
                uti: UTType(filenameExtension: ext)?.identifier ?? "public.data", captureDate: captureDate,
                width: video?.width, height: video?.height, durationSeconds: video?.durationSeconds,
                cameraMake: nil, cameraModel: nil, latitude: nil, longitude: nil, livePairKey: pairKey,
                sourceDeviceID: plan.deviceID, sourceDeviceName: plan.deviceName, deviceFileKey: keys[i],
                importSessionID: session.id, importedAt: stamp, verifiedAt: stamp, deletedFromDeviceAt: nil))
        }

        var updated = session
        updated.copied += 1
        updated.bytes += records.reduce(Int64(0)) { $0 + $1.sizeBytes }
        if converted { updated.convertedByDevice = true }

        var saved: [ItemRecord] = []
        do {
            try library.index.transaction {
                for record in records {
                    var row = record
                    row.id = try library.index.insertItem(record)
                    saved.append(row)
                }
                try library.index.updateSession(updated)
                try library.index.clearSkipped(keys: [baseKey])
            }
        } catch {
            removePlaced()
            return .stop
        }
        do {
            for row in saved { try library.manifest.append(.imported(row)) }
        } catch {
            return .stop
        }
        session = updated
        return .copied(bytes: records.reduce(Int64(0)) { $0 + $1.sizeBytes })
    }

    /// True if no two extensions are equal, ignoring case (APFS is usually case-insensitive).
    private static func distinct(_ exts: [String?]) -> Bool {
        let lowered = exts.map { $0?.lowercased() }
        return Set(lowered).count == lowered.count
    }

    /// The name a downloaded file is stored under: the catalog name, sanitized, with the
    /// downloaded file's extension if the device converted it on the way.
    private static func storedName(for fileName: String, downloaded: URL) -> (name: String, converted: Bool) {
        let catalogExt = (fileName as NSString).pathExtension
        let downloadedExt = downloaded.pathExtension
        guard catalogExt.lowercased() != downloadedExt.lowercased() else {
            return (FileNamer.sanitize(fileName), false)
        }
        let base = (fileName as NSString).deletingPathExtension
        return (FileNamer.sanitize(downloadedExt.isEmpty ? base : "\(base).\(downloadedExt)"), true)
    }

    // MARK: - Helpers

    static let notOnDeviceReason = "notOnDevice"
    static let sidecarMissingReason = "A Live Photo video or edit file of this item could not be copied from the iPhone"
    static let liveVideoUndecodableReason = "The Live Photo video could not be read"
    static let sidecarNameClashReason = "The files of this item can't be stored under one name"

    /// Removes everything inside `dir` (leftovers of an earlier run), keeping `dir` itself.
    private static func emptyDirectory(_ dir: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for entry in entries { try? fm.removeItem(at: entry) }
    }

    /// Best-effort write of the running counters; the final write happens in `finish`.
    private func persistCounters(_ session: SessionRecord) {
        try? library.index.updateSession(session)
    }

    private func finish(
        _ session: SessionRecord, notOnDevice: [CatalogItem], failed: [(item: CatalogItem, reason: String)]
    ) -> ImportSessionResult {
        var final = session
        final.finishedAt = now()
        try? library.index.updateSession(final)
        try? library.manifest.append(.session(final))
        return ImportSessionResult(session: final, notOnDevice: notOnDevice, failed: failed)
    }

    private static func seconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
