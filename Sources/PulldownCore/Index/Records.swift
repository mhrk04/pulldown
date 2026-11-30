import Foundation

/// One file in the library, as stored in the `items` table.
public struct ItemRecord: Sendable, Equatable, Codable {
    public var id: Int64?
    public var relativePath: String
    public var originalFilename: String
    public var sizeBytes: Int64
    public var sha256: String
    public var mediaKind: MediaKind
    public var uti: String
    public var captureDate: Date
    public var width: Int?
    public var height: Int?
    public var durationSeconds: Double?
    public var cameraMake: String?
    public var cameraModel: String?
    public var latitude: Double?
    public var longitude: Double?
    public var livePairKey: String?
    public var sourceDeviceID: String?
    public var sourceDeviceName: String?
    public var deviceFileKey: String?
    public var importSessionID: String?
    public var importedAt: Date
    public var verifiedAt: Date
    public var deletedFromDeviceAt: Date?

    public init(
        id: Int64?,
        relativePath: String,
        originalFilename: String,
        sizeBytes: Int64,
        sha256: String,
        mediaKind: MediaKind,
        uti: String,
        captureDate: Date,
        width: Int?,
        height: Int?,
        durationSeconds: Double?,
        cameraMake: String?,
        cameraModel: String?,
        latitude: Double?,
        longitude: Double?,
        livePairKey: String?,
        sourceDeviceID: String?,
        sourceDeviceName: String?,
        deviceFileKey: String?,
        importSessionID: String?,
        importedAt: Date,
        verifiedAt: Date,
        deletedFromDeviceAt: Date?
    ) {
        self.id = id
        self.relativePath = relativePath
        self.originalFilename = originalFilename
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.mediaKind = mediaKind
        self.uti = uti
        self.captureDate = captureDate
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.latitude = latitude
        self.longitude = longitude
        self.livePairKey = livePairKey
        self.sourceDeviceID = sourceDeviceID
        self.sourceDeviceName = sourceDeviceName
        self.deviceFileKey = deviceFileKey
        self.importSessionID = importSessionID
        self.importedAt = importedAt
        self.verifiedAt = verifiedAt
        self.deletedFromDeviceAt = deletedFromDeviceAt
    }
}

/// A device that has been seen by the library.
public struct DeviceRecord: Sendable, Equatable, Codable {
    public var id: String
    public var name: String
    public var firstSeen: Date

    public init(id: String, name: String, firstSeen: Date) {
        self.id = id
        self.name = name
        self.firstSeen = firstSeen
    }
}

public enum SessionStatus: String, Sendable, Codable {
    case running, completed, cancelled, interrupted
}

/// One import run from one device.
public struct SessionRecord: Sendable, Equatable, Codable {
    public var id: String
    public var deviceID: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var status: SessionStatus
    public var copied: Int
    public var deduplicated: Int
    public var skippedExisting: Int
    public var skippedICloud: Int
    public var failed: Int
    public var bytes: Int64
    public var convertedByDevice: Bool

    public init(
        id: String,
        deviceID: String,
        startedAt: Date,
        finishedAt: Date?,
        status: SessionStatus,
        copied: Int,
        deduplicated: Int,
        skippedExisting: Int,
        skippedICloud: Int,
        failed: Int,
        bytes: Int64,
        convertedByDevice: Bool
    ) {
        self.id = id
        self.deviceID = deviceID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.copied = copied
        self.deduplicated = deduplicated
        self.skippedExisting = skippedExisting
        self.skippedICloud = skippedICloud
        self.failed = failed
        self.bytes = bytes
        self.convertedByDevice = convertedByDevice
    }
}
