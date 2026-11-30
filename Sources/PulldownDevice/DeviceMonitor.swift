import Foundation
import ImageCaptureCore
import PulldownCore

public enum DeviceState: Sendable, Equatable {
    case noDevice
    case needsUnlockAndTrust(name: String)
    case loadingCatalog(name: String)
    case ready(deviceID: String, name: String)
    case accessDenied(name: String)
}

/// Carries a non-Sendable ImageCaptureCore object to the main actor. IC objects are
/// created and used on the main thread here; the box only satisfies the checker for the hop.
private struct MainHop<T>: @unchecked Sendable { let value: T }

/// Watches for a USB-connected camera device (the iPhone), opens a session on it and
/// publishes its state. Tracks one device at a time: the first camera seen.
@MainActor
public final class DeviceMonitor: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    public let states: AsyncStream<DeviceState>
    public private(set) var state: DeviceState = .noDevice
    public private(set) var source: (any PhotoSource)?

    private let continuation: AsyncStream<DeviceState>.Continuation
    private let browser = ICDeviceBrowser()
    private var device: ICCameraDevice?
    private var iccSource: ICCPhotoSource?
    private var catalogComplete = false

    public override init() {
        let (stream, continuation) = AsyncStream.makeStream(of: DeviceState.self, bufferingPolicy: .bufferingNewest(16))
        self.states = stream
        self.continuation = continuation
        super.init()
        browser.delegate = self
        let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
        continuation.yield(.noDevice)
    }

    public func start() { browser.start() }

    public func stop() {
        browser.stop()
        if let device { device.requestCloseSession() }
        clearDevice()
    }

    /// Returns the current source after the catalog is complete, or throws `.disconnected`.
    /// Callers (e.g. deletion) call `catalog()` on it again to get fresh handles.
    public func refreshCatalogSource() async throws -> any PhotoSource {
        guard let source, case .ready = state else { throw SourceError.disconnected }
        return source
    }

    // MARK: - State

    private var deviceName: String { device?.name ?? "iPhone" }

    private func emit(_ new: DeviceState) {
        guard new != state else { return }
        state = new
        continuation.yield(new)
    }

    private func evaluate() {
        guard let device else { emit(.noDevice); return }
        if device.isAccessRestrictedAppleDevice {
            emit(.needsUnlockAndTrust(name: deviceName))
        } else if catalogComplete {
            let src = iccSource ?? ICCPhotoSource(device: device)
            iccSource = src
            source = src
            emit(.ready(deviceID: src.deviceID, name: deviceName))
        } else {
            emit(.loadingCatalog(name: deviceName))
        }
    }

    private func clearDevice() {
        iccSource?.markRemoved()
        iccSource = nil
        source = nil
        device = nil
        catalogComplete = false
        emit(.noDevice)
    }

    private func isCurrent(_ other: ICDevice) -> Bool { device.map { $0 === other } ?? false }

    /// IC usually calls delegates on the main thread; hop there if not.
    nonisolated private func hop(_ device: ICDevice, _ body: @escaping @MainActor @Sendable (DeviceMonitor, ICDevice) -> Void) {
        let box = MainHop(value: device)
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(self, box.value) }
        } else {
            DispatchQueue.main.async { body(self, box.value) }
        }
    }

    // MARK: - ICDeviceBrowserDelegate

    nonisolated public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        hop(device) { me, device in
            guard me.device == nil, let camera = device as? ICCameraDevice else { return }
            me.device = camera
            me.catalogComplete = false
            camera.delegate = me
            me.evaluate()
            camera.requestOpenSession()
        }
    }

    nonisolated public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        hop(device) { me, device in if me.isCurrent(device) { me.clearDevice() } }
    }

    nonisolated public func deviceBrowser(_ browser: ICDeviceBrowser, deviceDidChangeName device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.evaluate() } }
    }

    // MARK: - ICDeviceDelegate

    nonisolated public func didRemove(_ device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.clearDevice() } }
    }

    nonisolated public func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        hop(device) { me, device in
            guard me.isCurrent(device) else { return }
            if error != nil, me.device?.isAccessRestrictedAppleDevice == false {
                me.emit(.accessDenied(name: me.deviceName))
            } else {
                me.evaluate()
            }
        }
    }

    nonisolated public func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}

    nonisolated public func deviceDidBecomeReady(_ device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.evaluate() } }
    }

    nonisolated public func deviceDidChangeName(_ device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.evaluate() } }
    }

    // MARK: - ICCameraDeviceDelegate

    nonisolated public func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        hop(device) { me, device in
            guard me.isCurrent(device) else { return }
            me.catalogComplete = true
            me.evaluate()
        }
    }

    nonisolated public func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.evaluate() } }
    }

    nonisolated public func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        hop(device) { me, device in if me.isCurrent(device) { me.evaluate() } }
    }

    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated public func cameraDevice(
        _ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?
    ) {}
    nonisolated public func cameraDevice(
        _ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?
    ) {}
    nonisolated public func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated public func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
}
