import AppKit
import CoreAudio
import Darwin
import IOKit
import SystemConfiguration

enum AwakeConditions {
    static func idleSeconds() -> Int {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard entry != 0 else { return 0 }
        defer { IOObjectRelease(entry) }
        let raw = IORegistryEntryCreateCFProperty(entry, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)
        return Int((raw?.takeRetainedValue() as? NSNumber)?.uint64Value ?? 0) / 1_000_000_000
    }

    static func addresses() -> Set<String> {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return [] }
        defer { freeifaddrs(head) }
        var result: Set<String> = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let node = cursor {
            let item = node.pointee
            cursor = item.ifa_next
            guard let addr = item.ifa_addr, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  addr.pointee.sa_family == AF_INET || addr.pointee.sa_family == AF_INET6,
                  addr.pointee.sa_len > 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                result.insert(String(cString: host).components(separatedBy: "%")[0].lowercased())
            }
        }
        return result
    }

    static func dnsServers() -> Set<String> {
        guard let store = SCDynamicStoreCreate(nil, "iNexoTools" as CFString, nil, nil),
              let values = SCDynamicStoreCopyMultiple(store, nil, ["State:/Network/.*DNS"] as CFArray)
                as? [String: [String: Any]] else { return [] }
        return Set(values.values.flatMap { $0["ServerAddresses"] as? [String] ?? [] }.map { $0.lowercased() })
    }

    static func usbDevices() -> Set<String> {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: Set<String> = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if let name = IORegistryEntryCreateCFProperty(entry, "USB Product Name" as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, !name.isEmpty {
                devices.insert(name)
            }
            IOObjectRelease(entry)
        }
        return devices
    }

    static func audioOutput() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &device) == noErr, device != 0 else { return nil }
        address.mSelector = kAudioObjectPropertyName
        // CoreAudio returns an owned CFString in the output slot.
        var value: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func cpuTicks() -> (busy: UInt64, all: UInt64)? {
        var sample = host_cpu_load_info()
        let capacity = MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &sample) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let busy = UInt64(sample.cpu_ticks.0) + UInt64(sample.cpu_ticks.1) + UInt64(sample.cpu_ticks.3)
        return (busy, busy + UInt64(sample.cpu_ticks.2))
    }

    // Read one byte directly from an explicitly chosen file, never write to the disk.
    // An external enclosure may still enforce its own sleep policy.
    static func touchExternalDrive(_ url: URL) -> Bool {
        guard url.isFileURL, let facts = try? url.resourceValues(forKeys: [
            .isRegularFileKey, .volumeIsInternalKey, .volumeIsLocalKey, .fileSizeKey
        ]), facts.isRegularFile == true, facts.volumeIsInternal == false,
        facts.volumeIsLocal == true, (facts.fileSize ?? 0) > 0 else { return false }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              fcntl(fd, F_NOCACHE, 1) != -1 else { return false }
        var byte: UInt8 = 0
        return pread(fd, &byte, 1, 0) == 1
    }
}
