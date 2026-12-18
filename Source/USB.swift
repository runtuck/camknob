// IOKit: finding UVC cameras, reading their configuration descriptor, and sending control requests on endpoint 0.
// Also CoreMediaIO, to notice when any app starts using a camera. Nothing here needs a permission.

import CoreMediaIO
import Foundation
import IOKit
import IOKit.usb

// The IOKit plug-in UUIDs are C macros that Swift can't import.
private func uuid(_ s: String) -> CFUUID { CFUUIDCreateFromString(nil, s as CFString) }
nonisolated(unsafe) private let plugInInterfaceID = uuid("C244E858-109C-11D4-91D4-0050E4C6426F")      // kIOCFPlugInInterfaceID
nonisolated(unsafe) private let interfaceUserClientTypeID = uuid("2D9786C6-9EF3-11D4-AD51-000A27052861") // kIOUSBInterfaceUserClientTypeID
nonisolated(unsafe) private let interfaceInterfaceID190 = uuid("8FDB8455-74A6-11D6-97B1-003065D3608E")   // kIOUSBInterfaceInterfaceID190
nonisolated(unsafe) private let deviceUserClientTypeID = uuid("9DC7B780-9EC0-11D4-A54F-000A27052861")    // kIOUSBDeviceUserClientTypeID
nonisolated(unsafe) private let deviceInterfaceID = uuid("5C8187D0-9EF3-11D4-8B45-000A27052861")         // kIOUSBDeviceInterfaceID

typealias InterfaceRef = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>?>
typealias DeviceRef = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface>?>

/// One UVC camera as IOKit sees it.
struct USBCamera: Sendable {
    var key: CameraKey
    let name: String
    let vendorID: UInt16
    let productID: UInt16
    let locationID: UInt32
    let interfaceNumber: UInt8
    let info: VideoControlInfo
    let registryID: UInt64

    var captureUniqueID: String { UVC.captureUniqueID(locationID: locationID, vendorID: vendorID, productID: productID) }
}

enum USBScanner {
    private static func matching() -> CFMutableDictionary {
        let match = IOServiceMatching("IOUSBHostInterface") as NSMutableDictionary
        match["bInterfaceClass"] = Int(UVC.classVideo)
        match["bInterfaceSubClass"] = Int(UVC.subclassVideoControl)
        return match
    }

    static func property<T>(_ entry: io_registry_entry_t, _ key: String) -> T? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
    }

    /// Every VideoControl interface on the bus, with its camera's identity and declared controls.
    static func scan() -> [(camera: USBCamera, device: UVCDevice)] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching(), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [(USBCamera, UVCDevice)] = []
        var candidates: [CameraKey.Candidate] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(parent) }
            guard let vid: Int = property(parent, "idVendor"), let pid: Int = property(parent, "idProduct"),
                  let ifNum: Int = property(service, "bInterfaceNumber") else { continue }
            let location: Int = property(parent, "locationID") ?? 0
            let serial: String? = property(parent, "USB Serial Number") ?? property(parent, "kUSBSerialNumberString")
            let rawName: String = property(parent, "USB Product Name") ?? property(parent, "kUSBProductString") ?? "USB Camera"
            guard let config = configurationDescriptor(parent) else { continue }
            let vcs = DescriptorParser.videoControls(in: config)
            guard let info = vcs.first(where: { Int($0.interfaceNumber) == ifNum }) else { continue }
            guard let device = UVCDevice(service: service, interfaceNumber: UInt8(truncatingIfNeeded: ifNum)) else { continue }
            var registryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &registryID)
            let key = CameraKey(vendorID: UInt16(truncatingIfNeeded: vid), productID: UInt16(truncatingIfNeeded: pid),
                                serial: serial, locationID: UInt32(truncatingIfNeeded: location))
            candidates.append(.init(vendorID: UInt16(truncatingIfNeeded: vid), productID: UInt16(truncatingIfNeeded: pid), serial: serial,
                                    locationID: UInt32(truncatingIfNeeded: location), interface: UInt8(truncatingIfNeeded: ifNum)))
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
            out.append((USBCamera(key: key, name: name.isEmpty ? "USB Camera" : String(name), vendorID: UInt16(truncatingIfNeeded: vid),
                                  productID: UInt16(truncatingIfNeeded: pid), locationID: UInt32(truncatingIfNeeded: location),
                                  interfaceNumber: UInt8(truncatingIfNeeded: ifNum), info: info, registryID: registryID), device))
        }
        let keys = CameraKey.unique(candidates)
        return zip(out, keys).map { pair, key in
            var camera = pair.0
            camera.key = key
            return (camera, pair.1)
        }
    }

    /// The active configuration descriptor, read through the device user client (no need to open the device).
    private static func configurationDescriptor(_ device: io_service_t) -> [UInt8]? {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(device, deviceUserClientTypeID, plugInInterfaceID, &plugIn, &score) == KERN_SUCCESS,
              let plugIn, let vtable = plugIn.pointee else { return nil }
        defer { _ = vtable.pointee.Release(plugIn) }
        var raw: LPVOID?
        guard vtable.pointee.QueryInterface(plugIn, CFUUIDGetUUIDBytes(deviceInterfaceID), &raw) == S_OK, let raw else { return nil }
        let dev = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface>?.self)
        guard let dvt = dev.pointee else { return nil }
        defer { _ = dvt.pointee.Release(dev) }
        var count: UInt8 = 0
        _ = dvt.pointee.GetNumberOfConfigurations(dev, &count)
        var current: UInt8 = 0
        _ = dvt.pointee.GetConfiguration(dev, &current)
        // The descriptor of the configuration in use; the first one when the current one can't be told.
        var first: [UInt8]?
        for index in 0 ..< max(count, 1) {
            var desc: IOUSBConfigurationDescriptorPtr?
            guard dvt.pointee.GetConfigurationDescriptorPtr(dev, index, &desc) == KERN_SUCCESS, let desc else { continue }
            // The length comes from the device; IOKit's cached copy is at least that long. Cap it to a sane size.
            let total = Int(UInt16(littleEndian: desc.pointee.wTotalLength))
            guard total >= 9, total <= 16_384 else { continue }
            let bytes = [UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(desc), count: total))
            if current == 0 || desc.pointee.bConfigurationValue == current { return bytes }
            if first == nil { first = bytes }
        }
        return first
    }
}

/// The VideoControl interface of one camera: class GET requests and SET_CUR on endpoint 0, with timeouts.
/// The interface is never opened for exclusive use, so the camera keeps working in every other app.
final class UVCDevice: ControlIO, @unchecked Sendable {
    private let ref: InterfaceRef
    let interfaceNumber: UInt8

    init?(service: io_service_t, interfaceNumber: UInt8) {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, interfaceUserClientTypeID, plugInInterfaceID, &plugIn, &score) == KERN_SUCCESS,
              let plugIn, let vtable = plugIn.pointee else { return nil }
        defer { _ = vtable.pointee.Release(plugIn) }
        var raw: LPVOID?
        guard vtable.pointee.QueryInterface(plugIn, CFUUIDGetUUIDBytes(interfaceInterfaceID190), &raw) == S_OK, let raw else { return nil }
        ref = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBInterfaceInterface190>?.self)
        self.interfaceNumber = interfaceNumber
    }

    deinit {
        if let vt = ref.pointee { _ = vt.pointee.Release(ref) }
    }

    private func transfer(type: UInt8, request: UInt8, unit: UInt8, selector: UInt8, buffer: UnsafeMutableRawBufferPointer) -> Int? {
        guard let vt = ref.pointee, buffer.count <= 64 else { return nil }
        var req = IOUSBDevRequestTO(bmRequestType: type, bRequest: request, wValue: UVC.wValue(selector: selector),
                                    wIndex: UVC.wIndex(unit: unit, interface: interfaceNumber), wLength: UInt16(buffer.count),
                                    pData: buffer.baseAddress, wLenDone: 0, noDataTimeout: 400, completionTimeout: 800)
        guard vt.pointee.ControlRequestTO(ref, 0, &req) == KERN_SUCCESS else { return nil }
        return Int(req.wLenDone)
    }

    func get(_ request: UInt8, unit: UInt8, selector: UInt8, length: Int) -> [UInt8]? {
        guard length > 0, length <= 64 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        let done = buffer.withUnsafeMutableBytes { transfer(type: UVC.requestTypeGet, request: request, unit: unit, selector: selector, buffer: $0) }
        guard let done, done == length else { return nil }
        return buffer
    }

    func set(unit: UInt8, selector: UInt8, data: [UInt8]) -> Bool {
        guard !data.isEmpty, data.count <= 64 else { return false }
        var buffer = data
        let done = buffer.withUnsafeMutableBytes { transfer(type: UVC.requestTypeSet, request: UVC.setCur, unit: unit, selector: selector, buffer: $0) }
        return done == data.count
    }
}

/// Calls back (on the main queue) when USB video devices come or go. Several changes in a row arrive as one call.
@MainActor
final class USBWatcher {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private let changed: @MainActor () -> Void
    private var pending = false

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            let match = IOServiceMatching("IOUSBHostInterface") as NSMutableDictionary
            match["bInterfaceClass"] = Int(UVC.classVideo)
            match["bInterfaceSubClass"] = Int(UVC.subclassVideoControl)
            var iterator: io_iterator_t = 0
            let kr = IOServiceAddMatchingNotification(port, type, match, { context, iterator in
                USBWatcher.drain(iterator)
                guard let context else { return }
                let watcher = Unmanaged<USBWatcher>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { watcher.fire() }
            }, context, &iterator)
            if kr == KERN_SUCCESS {
                USBWatcher.drain(iterator) // arms the notification
                iterators.append(iterator)
            }
        }
    }

    nonisolated private static func drain(_ iterator: io_iterator_t) {
        while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
    }

    private func fire() {
        guard !pending else { return }
        pending = true
        // Give the driver a moment to finish setting the camera up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = false
                self?.changed()
            }
        }
    }

    func stop() {
        for i in iterators { IOObjectRelease(i) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }
}

/// Which cameras some app is streaming from right now, by CoreMediaIO device UID (the same string as
/// AVCaptureDevice.uniqueID). Reading this needs no camera permission.
@MainActor
final class CaptureWatcher {
    private(set) var running: Set<String> = []
    private let changed: @MainActor (_ startedUIDs: Set<String>) -> Void
    private var watched: Set<CMIOObjectID> = []
    private let runningAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))

    init(changed: @escaping @MainActor (Set<String>) -> Void) {
        self.changed = changed
        var devicesAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devicesAddress, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func devices() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private func uid(_ device: CMIOObjectID) -> String? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &value) == 0, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private func isRunning(_ device: CMIOObjectID) -> Bool {
        var address = runningAddress
        address.mScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal)
        address.mElement = CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == 0 else { return false }
        return value != 0
    }

    /// Re-reads every device's running state and reports cameras that just started streaming.
    func refresh() {
        var now: Set<String> = []
        for device in devices() {
            if !watched.contains(device) {
                watched.insert(device)
                var address = runningAddress
                CMIOObjectAddPropertyListenerBlock(device, &address, .main) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            if isRunning(device), let uid = uid(device) { now.insert(uid) }
        }
        let started = now.subtracting(running)
        running = now
        if !started.isEmpty { changed(started) }
    }
}
