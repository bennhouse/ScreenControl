import CoreGraphics
import Foundation
import IOKit

/// External displays that are plugged in but switched off in software.
///
/// A display turned off with `SLSConfigureDisplayEnabled` (by ScreenControl, another app, or an
/// earlier run whose record was lost) is no longer online for CoreGraphics, so it does not
/// appear in the active or online display lists. WindowServer still knows its ID, and the
/// monitor is still connected to a port: both are looked up here, so the panel can show it as
/// Off and turn it back on.
enum DisplayConnections {
    struct Offline {
        let id: CGDirectDisplayID
        let name: String?
    }

    /// External displays that are connected but not online, in WindowServer's order.
    static func offlineConnected() -> [Offline] {
        let known = knownDisplays()
        var onlineList = [CGDirectDisplayID](repeating: 0, count: 32)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(32, &onlineList, &onlineCount)
        let online = Set(onlineList.prefix(Int(onlineCount)))

        let candidates = known.filter { !online.contains($0) && CGDisplayIsBuiltin($0) == 0 && CGDisplayModelNumber($0) != 0 }
        guard !candidates.isEmpty else { return [] }

        // Each connected monitor stands for one display: those that are online take theirs first.
        var remaining = connectedMonitors()
        for id in online { if let index = remaining.firstIndex(where: { $0.matches(id) }) { remaining.remove(at: index) } }
        var result: [Offline] = []
        for id in candidates {
            guard let index = remaining.firstIndex(where: { $0.matches(id) }) else { continue }
            result.append(Offline(id: id, name: remaining[index].name))
            remaining.remove(at: index)
        }
        return result
    }

    // MARK: WindowServer

    private typealias GetDisplayList = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>, UnsafeMutablePointer<UInt32>) -> CGError
    private static let getDisplayList =
        PrivateAPI.symbol(dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY), "SLSGetDisplayList", as: GetDisplayList.self)
        ?? PrivateAPI.symbol(nil, "CGSGetDisplayList", as: GetDisplayList.self)

    /// Every display WindowServer knows in this session, including those switched off.
    private static func knownDisplays() -> [CGDirectDisplayID] {
        guard let getDisplayList else { return [] }
        var list = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard getDisplayList(32, &list, &count) == .success else { return [] }
        return Array(list.prefix(Int(min(count, 32))))
    }

    // MARK: IORegistry

    private struct Monitor {
        var vendor: UInt32?
        var model: UInt32
        var serial: UInt32?
        var name: String?

        func matches(_ id: CGDirectDisplayID) -> Bool {
            guard CGDisplayModelNumber(id) == model else { return false }
            if let vendor, CGDisplayVendorNumber(id) != vendor { return false }
            if let serial, serial != 0, CGDisplaySerialNumber(id) != 0, CGDisplaySerialNumber(id) != serial { return false }
            return true
        }
    }

    /// Monitors on a live link: a DisplayPort connection (USB-C, Thunderbolt) whose hot-plug
    /// signal is up. The port reports the monitor's EDID identity, whether or not macOS uses it.
    private static func connectedMonitors() -> [Monitor] {
        var monitors: [Monitor] = []
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateDisplayPort"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = properties?.takeRetainedValue() as? [String: Any] else { continue }
            let hotPlug = (dict["HPD_State"] as? NSNumber)?.intValue == 2 || (dict["Active"] as? Bool) == true
            guard hotPlug, let model = (dict["ProductID"] as? NSNumber)?.uint32Value else { continue }
            let edid = dict["EDID"] as? Data
            monitors.append(Monitor(
                vendor: edid.flatMap(vendorNumber),
                model: model,
                serial: (dict["SerialNumber"] as? NSNumber)?.uint32Value,
                name: dict["ProductName"] as? String
            ))
        }
        return monitors
    }

    /// The EDID manufacturer ID (bytes 8–9, big-endian), as `CGDisplayVendorNumber` gives it.
    private static func vendorNumber(_ edid: Data) -> UInt32? {
        guard edid.count >= 10, edid.prefix(8) == Data([0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0]) else { return nil }
        let bytes = [UInt8](edid.prefix(10))
        return UInt32(bytes[8]) << 8 | UInt32(bytes[9])
    }
}
