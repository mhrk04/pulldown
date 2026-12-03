import Foundation
import ImageCaptureCore
import Testing
import PulldownCore
@testable import PulldownDevice

// Device-free tests for the pure helpers in `ICCMapping` (Sources/PulldownDevice/ICCPhotoSource.swift).
// Error codes are the real ImageCaptureCore symbols (ImageCaptureConstants.h, domain ICErrorDomain).
// `deleteUsesFreshCatalog` is covered by `deleteUsesFreshCatalogHandles` in PulldownCoreTests/DeletionTests.swift.

private func icError(_ code: Int, underlying: NSError? = nil) -> NSError {
    var info: [String: Any] = [NSLocalizedDescriptionKey: "ic \(code)"]
    if let underlying { info[NSUnderlyingErrorKey] = underlying }
    return NSError(domain: ICErrorDomain, code: code, userInfo: info)
}

private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

private func item(_ name: String, _ date: Date, key: String? = nil, uti: String = "public.heic") -> CatalogItem {
    CatalogItem(handle: "h-\(name)", fileName: name, catalogSize: 100, creationDate: date, uti: uti, livePairKey: key)
}

// MARK: - mapError

@Test func mapErrorDisconnected() {
    // deviceRemoved wins regardless of the error.
    let arbitrary = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])
    #expect(ICCMapping.mapError(arbitrary, deviceRemoved: true) == .disconnected)
    #expect(ICCMapping.mapError(icError(ICReturnObjectError.Code.codeObjectDoesNotExist.rawValue), deviceRemoved: true) == .disconnected)

    // Connection-loss / not-open codes map to .disconnected even without a removal event.
    let codes = [
        ICLegacyReturn.Code.deviceNotOpenErr.rawValue,          // -9902
        ICLegacyReturn.Code.deviceNotFoundErr.rawValue,         // -9901
        ICReturn.Code.sessionNotOpened.rawValue,                // -9958
        ICReturnConnectionError.Code.driverExited.rawValue,     // -21350
        ICReturnConnectionError.Code.closedSessionSuddenly.rawValue, // -21349
        ICReturnConnectionError.Code.ejectedSuddenly.rawValue,  // -21348
    ]
    for code in codes {
        #expect(ICCMapping.mapError(icError(code), deviceRemoved: false) == .disconnected, "code \(code)")
    }
}

@Test func mapErrorNotOnDevice() {
    let codes = [
        ICReturnObjectError.Code.codeObjectDoesNotExist.rawValue, // -21450
        ICReturnObjectError.Code.codeObjectDataEmpty.rawValue,    // -21447 (0 bytes)
    ]
    for code in codes {
        #expect(ICCMapping.mapError(icError(code), deviceRemoved: false) == .notOnDevice, "code \(code)")
    }
    // downloadFailed with an underlying POSIX ENOENT → not on device.
    let enoent = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
    #expect(ICCMapping.mapError(icError(ICReturn.Code.downloadFailed.rawValue, underlying: enoent), deviceRemoved: false) == .notOnDevice)
}

@Test func mapErrorOther() {
    let err = NSError(domain: "com.example", code: 42, userInfo: [NSLocalizedDescriptionKey: "something odd"])
    #expect(ICCMapping.mapError(err, deviceRemoved: false) == .other("something odd"))
    // A plain downloadFailed (no ENOENT underneath) is not proof the file is missing.
    let plain = icError(ICReturn.Code.downloadFailed.rawValue)
    #expect(ICCMapping.mapError(plain, deviceRemoved: false) == .other(plain.localizedDescription))
}

// MARK: - livePairingFromNames

@Test func livePairFallback() {
    let items = [item("IMG_7.HEIC", t0), item("IMG_7.MOV", t0.addingTimeInterval(1), uti: "com.apple.quicktime-movie")]
    let out = ICCMapping.livePairingFromNames(items)
    #expect(out.map(\.fileName) == ["IMG_7.HEIC", "IMG_7.MOV"])
    #expect(out.map(\.livePairKey) == ["name:IMG_7", "name:IMG_7"])
}

@Test func livePairFallbackRespectsWindow() {
    let items = [item("IMG_7.HEIC", t0), item("IMG_7.MOV", t0.addingTimeInterval(5), uti: "com.apple.quicktime-movie")]
    let out = ICCMapping.livePairingFromNames(items)
    #expect(out.map(\.livePairKey) == [nil, nil])
}

@Test func livePairKeepsExistingKey() {
    let items = [
        item("IMG_9.HEIC", t0, key: "uuid-1"),
        item("IMG_9.MOV", t0.addingTimeInterval(1), key: "uuid-1", uti: "com.apple.quicktime-movie"),
        item("IMG_10.JPG", t0, uti: "public.jpeg"),
    ]
    let out = ICCMapping.livePairingFromNames(items)
    #expect(out == items)
}

@Test func livePairCaseInsensitive() {
    let items = [item("img_8.heic", t0), item("IMG_8.MOV", t0.addingTimeInterval(1.5), uti: "com.apple.quicktime-movie")]
    let out = ICCMapping.livePairingFromNames(items)
    #expect(out[0].livePairKey != nil)
    #expect(out[0].livePairKey == out[1].livePairKey)
    #expect(out[0].livePairKey?.lowercased() == "name:img_8")
}

// MARK: - sidecarItems (M9.1)

@Test func sidecarMappingFromFileInfo() {
    let files = [
        ICCMapping.SidecarFileInfo(handle: "oid:1", name: "IMG_7.MOV", fileSize: 2_820_439),
        ICCMapping.SidecarFileInfo(handle: "oid:2", name: "IMG_O7.aae", fileSize: 812),
        ICCMapping.SidecarFileInfo(handle: "oid:3", name: "IMG_7.xyz", fileSize: 5),
        ICCMapping.SidecarFileInfo(handle: "oid:4", name: nil, fileSize: 9),
    ]
    #expect(ICCMapping.sidecarItems(files) == [
        SidecarItem(handle: "oid:1", fileName: "IMG_7.MOV", catalogSize: 2_820_439, kind: .liveVideo),
        SidecarItem(handle: "oid:2", fileName: "IMG_O7.aae", catalogSize: 812, kind: .adjustment),
        // Anything else is still copied: deleting the still on the phone deletes it too.
        SidecarItem(handle: "oid:3", fileName: "IMG_7.xyz", catalogSize: 5, kind: .other),
        SidecarItem(handle: "oid:4", fileName: "", catalogSize: 9, kind: .other),
    ])
    #expect(ICCMapping.sidecarItems([]).isEmpty)
}

// MARK: - deviceID

@Test func deviceIDPreference() {
    #expect(ICCMapping.deviceID(persistentID: "P", serial: "S", name: "N") == "P")
    #expect(ICCMapping.deviceID(persistentID: nil, serial: "S", name: "N") == "S")
    #expect(ICCMapping.deviceID(persistentID: "", serial: "S", name: "N") == "S")
    #expect(ICCMapping.deviceID(persistentID: nil, serial: nil, name: "N") == "N")
    #expect(ICCMapping.deviceID(persistentID: "", serial: "", name: "N") == "N")
}
// MARK: - safeDownloadURL (SEC-2)
@Test func safeDownloadURLRejectsEscapes() {
    let dir = URL(fileURLWithPath: "/tmp/pulldown-incoming/abc", isDirectory: true)
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: "../x", fallback: "IMG_1.HEIC") == nil)
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: "a/b", fallback: "IMG_1.HEIC") == nil)
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: "..", fallback: "IMG_1.HEIC") == nil)
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: nil, fallback: "../y") == nil)
}
@Test func safeDownloadURLAcceptsNormalNames() {
    let dir = URL(fileURLWithPath: "/tmp/pulldown-incoming/abc", isDirectory: true)
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: "IMG_1.JPG", fallback: "IMG_1.HEIC")?.path
            == "/tmp/pulldown-incoming/abc/IMG_1.JPG")
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: nil, fallback: "IMG_1.HEIC")?.path
            == "/tmp/pulldown-incoming/abc/IMG_1.HEIC")
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: "", fallback: "IMG_1.HEIC")?.lastPathComponent
            == "IMG_1.HEIC")
    #expect(ICCMapping.safeDownloadURL(dir: dir, returnedName: FileNamer.sanitize("../x"), fallback: "f")?
                .deletingLastPathComponent().path == dir.path)
}

