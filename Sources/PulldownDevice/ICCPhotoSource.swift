import Foundation
import ImageCaptureCore
import os
import PulldownCore

/// Pure, device-free helpers used by `ICCPhotoSource`. Unit tested in `DeviceMappingTests`.
public enum ICCMapping {
    /// ICErrorDomain codes meaning the device went away or its session is not open.
    static let disconnectedCodes: Set<Int> = [
        ICLegacyReturn.Code.deviceNotOpenErr.rawValue,
        ICLegacyReturn.Code.deviceNotFoundErr.rawValue,
        ICReturn.Code.sessionNotOpened.rawValue,
        ICReturnConnectionError.Code.driverExited.rawValue,
        ICReturnConnectionError.Code.closedSessionSuddenly.rawValue,
        ICReturnConnectionError.Code.ejectedSuddenly.rawValue,
    ]

    /// ICErrorDomain codes meaning the file's bytes are not on the device (iCloud-only or 0 bytes).
    static let notOnDeviceCodes: Set<Int> = [
        ICReturnObjectError.Code.codeObjectDoesNotExist.rawValue,
        ICReturnObjectError.Code.codeObjectDataEmpty.rawValue,
    ]

    public static func mapError(_ nsError: NSError, deviceRemoved: Bool) -> SourceError {
        if deviceRemoved { return .disconnected }
        if nsError.domain == ICErrorDomain {
            if disconnectedCodes.contains(nsError.code) { return .disconnected }
            if notOnDeviceCodes.contains(nsError.code) { return .notOnDevice }
            if nsError.code == ICReturn.Code.downloadFailed.rawValue,
               let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain, underlying.code == Int(ENOENT) {
                return .notOnDevice
            }
        }
        return .other(nsError.localizedDescription)
    }

    /// Preference: persistent ID, then serial number, then name. Empty strings count as missing.
    public static func deviceID(persistentID: String?, serial: String?, name: String) -> String {
        if let persistentID, !persistentID.isEmpty { return persistentID }
        if let serial, !serial.isEmpty { return serial }
        return name
    }

    /// The URL of a file the device saved into `dir`, or nil if the name could point outside it.
    /// `returnedName` is what the device reported; nil or empty falls back to `fallback`.
    /// A name must be one path component: no `/`, not `.` or `..`.
    public static func safeDownloadURL(dir: URL, returnedName: String?, fallback: String) -> URL? {
        let name = (returnedName?.isEmpty == false) ? returnedName! : fallback
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            return nil
        }
        let base = dir.standardizedFileURL
        let url = base.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        guard url.deletingLastPathComponent().path == base.path else { return nil }
        return url
    }

    /// The catalog values of one `ICCameraFile.sidecarFiles` entry.
    public struct SidecarFileInfo: Sendable, Equatable {
        public let handle: String
        public let name: String?
        public let fileSize: Int64

        public init(handle: String, name: String?, fileSize: Int64) {
            self.handle = handle
            self.name = name
            self.fileSize = fileSize
        }
    }

    /// Maps a still's sidecar files to `SidecarItem`s (not implemented yet).
    public static func sidecarItems(_ files: [SidecarFileInfo]) -> [SidecarItem] {
        []
    }

    static let stillExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg"]
    static let movieExtensions: Set<String> = ["mov"]
    static let pairWindow: TimeInterval = 2

    /// Fallback Live Photo pairing for items without a `livePairKey`: same base name
    /// (case-insensitive), a HEIC/JPG still plus a MOV, created within 2 s of each other.
    /// The shared key is `"name:<still base name>"`. Order and already-keyed items are kept.
    public static func livePairingFromNames(_ items: [CatalogItem]) -> [CatalogItem] {
        func split(_ name: String) -> (base: String, ext: String) {
            let ns = name as NSString
            return (ns.deletingPathExtension, ns.pathExtension.lowercased())
        }

        var stills: [String: [Int]] = [:]
        var movies: [String: [Int]] = [:]
        for (i, item) in items.enumerated() where item.livePairKey == nil {
            let (base, ext) = split(item.fileName)
            guard !base.isEmpty else { continue }
            if stillExtensions.contains(ext) { stills[base.lowercased(), default: []].append(i) }
            else if movieExtensions.contains(ext) { movies[base.lowercased(), default: []].append(i) }
        }

        var keys: [Int: String] = [:]
        for (base, stillIdx) in stills {
            var free = movies[base] ?? []
            for s in stillIdx {
                let date = items[s].creationDate
                let best = free.enumerated()
                    .map { ($0.offset, abs(items[$0.element].creationDate.timeIntervalSince(date))) }
                    .filter { $0.1 <= pairWindow }
                    .min { $0.1 < $1.1 }
                guard let (pos, _) = best else { continue }
                let m = free.remove(at: pos)
                let key = "name:" + split(items[s].fileName).base
                keys[s] = key
                keys[m] = key
            }
        }
        guard !keys.isEmpty else { return items }

        return items.enumerated().map { i, item in
            guard let key = keys[i] else { return item }
            return CatalogItem(
                handle: item.handle, fileName: item.fileName, catalogSize: item.catalogSize,
                creationDate: item.creationDate, uti: item.uti, livePairKey: key)
        }
    }
}

/// `PhotoSource` over an `ICCameraDevice` whose session is open and whose catalog is complete.
/// Handles are only valid for files returned by the latest `catalog()` call on this connection.
public final class ICCPhotoSource: NSObject, PhotoSource, @unchecked Sendable {
    private struct State {
        var files: [String: ICCameraFile] = [:]
        var removed = false
    }

    private let device: ICCameraDevice
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    public let deviceID: String
    public let deviceName: String

    public init(device: ICCameraDevice) {
        self.device = device
        let name = device.name ?? "iPhone"
        self.deviceName = name
        self.deviceID = ICCMapping.deviceID(
            persistentID: device.persistentIDString, serial: device.serialNumberString, name: name)
        super.init()
    }

    /// Called by `DeviceMonitor` when the device disappears. All later calls throw `.disconnected`.
    public func markRemoved() {
        state.withLockUnchecked { $0.removed = true }
    }

    private var isRemoved: Bool { state.withLockUnchecked { $0.removed } }

    public func catalog() async throws -> [CatalogItem] {
        if isRemoved { throw SourceError.disconnected }
        var map: [String: ICCameraFile] = [:]
        var items: [CatalogItem] = []
        for file in (device.mediaFiles ?? []).compactMap({ $0 as? ICCameraFile }) {
            let handle = file.ptpObjectHandle != 0
                ? "\(file.ptpObjectHandle)"
                : "oid:" + String(UInt(bitPattern: ObjectIdentifier(file).hashValue), radix: 16)
            map[handle] = file
            let group = file.groupUUID
            items.append(CatalogItem(
                handle: handle,
                fileName: file.name ?? "",
                catalogSize: Int64(file.fileSize),
                creationDate: file.fileCreationDate ?? file.creationDate ?? .distantPast,
                uti: file.uti ?? "public.data",
                livePairKey: (group?.isEmpty ?? true) ? nil : group))
        }
        state.withLockUnchecked { $0.files = map }
        return ICCMapping.livePairingFromNames(items)
    }

    private func file(for handle: String) throws -> ICCameraFile {
        try state.withLockUnchecked { s in
            if s.removed { throw SourceError.disconnected }
            guard let file = s.files[handle] else {
                throw SourceError.other("Unknown handle \(handle); refresh the catalog")
            }
            return file
        }
    }

    public func download(_ item: CatalogItem, into directory: URL) async throws -> URL {
        let file = try file(for: item.handle)
        let safeName = FileNamer.sanitize(item.fileName)
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: directory,
            .saveAsFilename: safeName,
            .overwrite: true,
        ]
        let saved: String? = try await withCheckedThrowingContinuation { cont in
            _ = file.requestDownload(options: options) { [weak self] filename, error in
                if let error {
                    let removed = self?.isRemoved ?? true
                    cont.resume(throwing: ICCMapping.mapError(error as NSError, deviceRemoved: removed))
                } else {
                    cont.resume(returning: filename)
                }
            }
        }
        if isRemoved { throw SourceError.disconnected }
        guard let url = ICCMapping.safeDownloadURL(dir: directory, returnedName: saved, fallback: safeName) else {
            throw SourceError.other("The iPhone returned an unsafe file name")
        }
        return url
    }

    public func downloadSidecar(
        _ sidecar: SidecarItem, of item: CatalogItem, into directory: URL
    ) async throws -> URL {
        throw SourceError.other("sidecars not supported yet")
    }

    public func delete(_ items: [CatalogItem]) async throws -> [String: DeleteOutcome] {
        if isRemoved { throw SourceError.disconnected }
        var outcomes: [String: DeleteOutcome] = [:]
        var requested: [(handle: String, file: ICCameraFile)] = []
        for item in items {
            do { requested.append((item.handle, try file(for: item.handle))) }
            catch SourceError.disconnected { throw SourceError.disconnected }
            catch { outcomes[item.handle] = .failed("Not in current catalog") }
        }
        guard !requested.isEmpty else { return outcomes }

        let failedReasons = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: String]())
        let (succeeded, failed, error): ([ObjectIdentifier], [ObjectIdentifier], NSError?) =
            await withCheckedContinuation { cont in
                _ = device.requestDeleteFiles(
                    requested.map(\.file),
                    deleteFailed: { failures in
                        let pairs = failures.map { (ObjectIdentifier($0.value), $0.key.rawValue) }
                        failedReasons.withLock { reasons in
                            for (id, reason) in pairs { reasons[id] = reason }
                        }
                    },
                    completion: { result, error in
                        let ok = (result[.successful] ?? []).map { ObjectIdentifier($0) }
                        let bad = (result[.failed] ?? []).map { ObjectIdentifier($0) }
                        cont.resume(returning: (ok, bad, error as NSError?))
                    })
            }

        let reasons = failedReasons.withLock { $0 }
        let okSet = Set(succeeded)
        let badSet = Set(failed)
        if let error, okSet.isEmpty {
            let mapped = ICCMapping.mapError(error, deviceRemoved: isRemoved)
            if mapped == .disconnected { throw SourceError.disconnected }
        }
        for (handle, file) in requested {
            let id = ObjectIdentifier(file)
            if okSet.contains(id) && !badSet.contains(id) && reasons[id] == nil {
                outcomes[handle] = .deleted
            } else if let reason = reasons[id] {
                outcomes[handle] = .failed(reason)
            } else if let error {
                outcomes[handle] = .failed(error.localizedDescription)
            } else {
                outcomes[handle] = .failed("Device did not confirm deletion")
            }
        }
        return outcomes
    }
}
