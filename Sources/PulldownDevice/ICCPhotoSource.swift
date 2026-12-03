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

    /// Maps a file's sidecars to `SidecarItem`s, keeping their order. `.mov` is the Live Photo
    /// video and `.aae` an edit file (case-insensitive). Any other sidecar is kept as `.other`,
    /// because deleting the file on the phone deletes all its sidecars, so all must be copied.
    public static func sidecarItems(_ files: [SidecarFileInfo]) -> [SidecarItem] {
        files.map { file in
            let name = file.name ?? ""
            let kind: SidecarKind
            switch (name as NSString).pathExtension.lowercased() {
            case "mov": kind = .liveVideo
            case "aae": kind = .adjustment
            default: kind = .other
            }
            return SidecarItem(handle: file.handle, fileName: name, catalogSize: file.fileSize, kind: kind)
        }
    }

    /// A per-connection handle: the PTP object handle if the device reports one, else the
    /// object's identity (`oid:…`), which stays unique while the catalog holds the object.
    static func handle(for file: ICCameraItem) -> String {
        file.ptpObjectHandle != 0
            ? "\(file.ptpObjectHandle)"
            : "oid:" + String(UInt(bitPattern: ObjectIdentifier(file).hashValue), radix: 16)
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
            let handle = ICCMapping.handle(for: file)
            map[handle] = file
            // A Live Photo's video (and an edit file) is a sidecar of the still, never a
            // top-level item. groupUUID is shared by originals and their IMG_E* edits, so it
            // is not used for pairing. Sidecars need handles of their own for download.
            var infos: [ICCMapping.SidecarFileInfo] = []
            for sidecar in (file.sidecarFiles ?? []).compactMap({ $0 as? ICCameraFile }) {
                let sidecarHandle = ICCMapping.handle(for: sidecar)
                map[sidecarHandle] = sidecar
                infos.append(ICCMapping.SidecarFileInfo(
                    handle: sidecarHandle, name: sidecar.name, fileSize: Int64(sidecar.fileSize)))
            }
            items.append(CatalogItem(
                handle: handle,
                fileName: file.name ?? "",
                catalogSize: Int64(file.fileSize),
                creationDate: file.fileCreationDate ?? file.creationDate ?? .distantPast,
                uti: file.uti ?? "public.data",
                livePairKey: nil,
                sidecars: ICCMapping.sidecarItems(infos)))
        }
        state.withLockUnchecked { $0.files = map }
        return items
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
        try await requestDownload(try file(for: item.handle), fileName: item.fileName, into: directory)
    }

    /// Downloads the sidecar's own `ICCameraFile` (not the still with the sidecar option), so
    /// it lands under a name Pulldown chose.
    public func downloadSidecar(
        _ sidecar: SidecarItem, of item: CatalogItem, into directory: URL
    ) async throws -> URL {
        try await requestDownload(try file(for: sidecar.handle), fileName: sidecar.fileName, into: directory)
    }

    private func requestDownload(_ file: ICCameraFile, fileName: String, into directory: URL) async throws -> URL {
        let safeName = FileNamer.sanitize(fileName)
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

    /// Deletes the top-level files. The phone removes their sidecars with them.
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
