import Foundation
import os

/// Copies the items of an `ImportPlan` from a `PhotoSource` into a `Library`.
///
/// Per item: download into a private dir in `incoming/` → fsync → read-back sha256 →
/// decode → atomic rename into Originals (or reuse an identical file) → one DB
/// transaction (item row + session counters) → manifest append. The incoming dir is
/// removed on every exit path, and `incoming/` is emptied when a run starts.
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
        var totalBytes = firstPass.reduce(Int64(0)) { $0 + $1.catalogSize }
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
                totalBytes += item.catalogSize
            }
            let outcome = await importOne(item, plan: plan, session: &session)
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
            completedBytes += item.catalogSize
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
        let catalogExt = (item.fileName as NSString).pathExtension
        let downloadedExt = downloaded.pathExtension
        let converted = catalogExt.lowercased() != downloadedExt.lowercased()
        let storedName: String
        if converted {
            let base = (item.fileName as NSString).deletingPathExtension
            storedName = FileNamer.sanitize(downloadedExt.isEmpty ? base : "\(base).\(downloadedExt)")
        } else {
            storedName = FileNamer.sanitize(item.fileName)
        }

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

    // MARK: - Helpers

    static let notOnDeviceReason = "notOnDevice"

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
