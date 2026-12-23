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
        let dies = samples.filter { sample in
            sample.name.localizedCaseInsensitiveContains("tdie")
                && sample.value.isFinite && (15...115).contains(sample.value)
        }
        guard let hottest = dies.max(by: { $0.value < $1.value }) else { return nil }
        let gauges = samples.filter { sample in
            sample.name.localizedCaseInsensitiveContains("gas gauge")
                && sample.value.isFinite && (0...80).contains(sample.value)
        }
        let battery = gauges.isEmpty ? nil : gauges.map(\.value).reduce(0, +) / Double(gauges.count)
        return ChipTemperature(hotspot: hottest.value, sensor: hottest.name, battery: battery)
    }

    static func read() -> ChipTemperature? { reader.read() }

    private static let reader = Reader()

    private final class Reader {
        private typealias Client = OpaquePointer
        private typealias Service = OpaquePointer
        private typealias Event = OpaquePointer
        private typealias Create = @convention(c) (CFAllocator?) -> Client?
        private typealias SetMatching = @convention(c) (Client, CFDictionary?) -> Void
        private typealias CopyServices = @convention(c) (Client) -> CFArray?
        private typealias CopyEvent = @convention(c) (Service, Int64, Int32, Int64) -> Event?
        private typealias GetFloat = @convention(c) (Event, UInt32) -> Double
        private typealias CopyProperty = @convention(c) (Service, CFString) -> Unmanaged<CFTypeRef>?
        private typealias Release = @convention(c) (CFTypeRef) -> Void

        private let create: Create?
        private let setMatching: SetMatching?
        private let copyServices: CopyServices?
        private let copyEvent: CopyEvent?
        private let getFloat: GetFloat?
        private let copyProperty: CopyProperty?
        private let release: Release?
        private var client: Client?
        private var services: CFArray?
        private var ready = false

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
            release = symbol("CFRelease", Release.self)
        }

        func read() -> ChipTemperature? {
            guard prepare(), let services, let copyEvent, let getFloat, let copyProperty, let release else { return nil }
            var samples: [(name: String, value: Double)] = []
            let count = CFArrayGetCount(services)
            for index in 0..<count {
                let service = unsafeBitCast(CFArrayGetValueAtIndex(services, index), to: Service.self)
                guard let event = copyEvent(service, 15, 0, 0) else { continue }
                let value = getFloat(event, 0xf0000)
                release(unsafeBitCast(event, to: CFTypeRef.self))
                guard value.isFinite else { continue }
                let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? "传感器"
                samples.append((name, value))
            }
            return HardwareTemperature.select(samples)
        }

        private func prepare() -> Bool {
            if ready { return services != nil }
            ready = true
            guard let create, let setMatching, let copyServices, let client = create(kCFAllocatorDefault) else { return false }
            let matching = ["PrimaryUsagePage": Int32(0xff00), "PrimaryUsage": Int32(5)] as CFDictionary
            setMatching(client, matching)
            guard let services = copyServices(client), CFArrayGetCount(services) > 0 else { return false }
            self.client = client
            self.services = services
            return true
        }
    }
}
