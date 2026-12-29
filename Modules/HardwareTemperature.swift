import Foundation

struct ChipTemperature: Equatable {
    var hotspot: Double
    var sensor: String
    var battery: Double?

    var menuText: String { String(format: "%.0f°C", hotspot.rounded()) }
    var detail: String { String(format: "芯片 %.1f°C · %@", hotspot, sensor) }
}

enum HardwareTemperature {
    static func select(_ samples: [(name: String, value: Double)]) -> ChipTemperature? {
        readings(samples).chip
    }

    struct Readings {
        let chip: ChipTemperature?
        let battery: Double?
    }

    static func readings(_ samples: [(name: String, value: Double)]) -> Readings {
        let dies = samples.filter { sample in
            sample.name.localizedCaseInsensitiveContains("tdie")
                && sample.value.isFinite && (15...115).contains(sample.value)
        }
        let gauges = samples.filter { sample in
            sample.name.localizedCaseInsensitiveContains("gas gauge")
                && sample.value.isFinite && (0.1...80).contains(sample.value)
        }
        let battery = gauges.isEmpty ? nil : gauges.map(\.value).reduce(0, +) / Double(gauges.count)
        let chip = dies.max(by: { $0.value < $1.value }).map {
            ChipTemperature(hotspot: $0.value, sensor: $0.name, battery: battery)
        }
        return Readings(chip: chip, battery: battery)
    }

    // All HID calls, including discovery after wake, run on the sampling queue.
    static func readSensors() -> Readings { reader.read() }

    private static let reader = Reader()

    private final class Reader {
        private typealias Client = OpaquePointer
        private typealias Service = OpaquePointer
        private typealias Event = OpaquePointer
        private typealias Create = @convention(c) (CFAllocator?) -> Client?
        private typealias SetMatching = @convention(c) (Client, CFDictionary?) -> Void
        private typealias CopyServices = @convention(c) (Client) -> Unmanaged<CFArray>?
        private typealias CopyEvent = @convention(c) (Service, Int64, Int32, Int64) -> Event?
        private typealias GetFloat = @convention(c) (Event, UInt32) -> Double
        private typealias CopyProperty = @convention(c) (Service, CFString) -> Unmanaged<CFTypeRef>?

        private let create: Create?
        private let setMatching: SetMatching?
        private let copyServices: CopyServices?
        private let copyEvent: CopyEvent?
        private let getFloat: GetFloat?
        private let copyProperty: CopyProperty?
        private var client: Client?
        private var services: CFArray?
        private var retryAfter = Date.distantPast

        init() {
            let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
            func symbol<T>(_ name: String, _ type: T.Type) -> T? {
                guard let pointer = dlsym(handle, name) else { return nil }
                return unsafeBitCast(pointer, to: type)
            }
            create = symbol("IOHIDEventSystemClientCreate", Create.self)
            setMatching = symbol("IOHIDEventSystemClientSetMatching", SetMatching.self)
            copyServices = symbol("IOHIDEventSystemClientCopyServices", CopyServices.self)
            copyEvent = symbol("IOHIDServiceClientCopyEvent", CopyEvent.self)
            getFloat = symbol("IOHIDEventGetFloatValue", GetFloat.self)
            copyProperty = symbol("IOHIDServiceClientCopyProperty", CopyProperty.self)
        }

        deinit {
            if let client { Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(client)).release() }
        }

        func read() -> Readings {
            guard prepare(), let services, let copyEvent, let getFloat, let copyProperty else {
                return Readings(chip: nil, battery: nil)
            }
            var samples: [(name: String, value: Double)] = []
            let count = CFArrayGetCount(services)
            for index in 0..<count {
                let service = unsafeBitCast(CFArrayGetValueAtIndex(services, index), to: Service.self)
                guard let event = copyEvent(service, 15, 0, 0) else { continue }
                let value = getFloat(event, 0xf0000)
                Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(event)).release()
                guard value.isFinite else { continue }
                let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? "传感器"
                samples.append((name, value))
            }
            let result = HardwareTemperature.readings(samples)
            if result.chip == nil && samples.isEmpty {
                self.services = nil
                retryAfter = Date().addingTimeInterval(60)
            }
            return result
        }

        private func prepare() -> Bool {
            if services != nil { return true }
            guard Date() >= retryAfter, let create, let setMatching, let copyServices else { return false }
            retryAfter = Date().addingTimeInterval(60)
            if client == nil { client = create(kCFAllocatorDefault) }
            guard let client else { return false }
            let matching = ["PrimaryUsagePage": Int32(0xff00), "PrimaryUsage": Int32(5)] as CFDictionary
            setMatching(client, matching)
            guard let services = copyServices(client)?.takeRetainedValue(), CFArrayGetCount(services) > 0 else { return false }
            self.services = services
            retryAfter = .distantPast
            return true
        }
    }
}
