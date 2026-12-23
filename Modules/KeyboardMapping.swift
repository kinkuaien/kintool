import Foundation
import IOKit
import IOKit.hidsystem

enum KeyboardModifier: UInt64, CaseIterable, Identifiable, Codable {
    case control = 0xe0, shift, option, command
    case rightControl, rightShift, rightOption, rightCommand
    case capsLock = 0x39

    var id: Self { self }
    var usage: UInt64 { 0x700000000 | rawValue }

    var label: String {
        switch self {
        case .control: "左 Control"
        case .shift: "左 Shift"
        case .option: "左 Option（Alt）"
        case .command: "左 Command（Win）"
        case .rightControl: "右 Control"
        case .rightShift: "右 Shift"
        case .rightOption: "右 Option（Alt）"
        case .rightCommand: "右 Command（Win）"
        case .capsLock: "Caps Lock"
        }
    }
}

struct MappingKeyboard: Identifiable, Equatable {
    let id: UInt64
    let name: String
    let transport: String
    var canRemember = false
}

struct KeyboardIdentity: Codable, Equatable, Hashable {
    let transport: String
    let vendor: UInt64
    let product: UInt64
    let identifier: String

    init?(transport: String, vendor: UInt64, product: UInt64, serial: String?, physicalID: String? = nil) {
        guard vendor != 0, product != 0 else { return nil }
        if transport.hasPrefix("Bluetooth"), let physicalID, let uuid = UUID(uuidString: physicalID),
           uuid.uuidString != "00000000-0000-0000-0000-000000000000" {
            identifier = "bluetooth:" + uuid.uuidString
        } else {
            let placeholders: Set = ["unknown", "serial number", "not available", "not specified",
                                     "not supported", "not provided", "none", "n/a", "default", "null"]
            guard let serial = serial?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !placeholders.contains(serial.lowercased()),
                  serial.contains(where: { $0.isLetter || ($0.isNumber && $0 != "0") }) else { return nil }
            identifier = "serial:" + serial
        }
        self.transport = transport
        self.vendor = vendor
        self.product = product
    }
}

@MainActor
final class KeyboardMapping {
    private typealias Rules = [UInt64: UInt64]
    private struct Applied {
        let original: Rules
        let current: Rules
        let choices: [KeyboardModifier: KeyboardModifier]
    }

    private struct Profile: Codable {
        let identity: KeyboardIdentity
        let choices: [KeyboardModifier: KeyboardModifier]
    }

    private struct Connection {
        var device: MappingKeyboard
        let service: IOHIDServiceClient
        let identity: KeyboardIdentity?
    }

    private let defaults = UserDefaults.standard
    private static let profilesKey = "keyboardMappingProfiles"
    private lazy var profiles: [Profile] = {
        guard let data = defaults.data(forKey: Self.profilesKey) else { return [] }
        return (try? PropertyListDecoder().decode([Profile].self, from: data)) ?? []
    }()
    private var reconnectTimer: Timer?
    private var reconnectAttempts: [UInt64: Int] = [:]

    private let client = IOHIDEventSystemClientCreateSimpleClient(nil)
    private var applied: [UInt64: Applied] = [:]
    private static let key = "UserKeyMapping" as CFString
    private static let source = "HIDKeyboardModifierMappingSrc"
    private static let destination = "HIDKeyboardModifierMappingDst"

    nonisolated static let swapped: [KeyboardModifier: KeyboardModifier] = [
        .option: .command, .command: .option, .rightOption: .rightCommand, .rightCommand: .rightOption,
    ]

    nonisolated static func plan(_ choices: [KeyboardModifier: KeyboardModifier], over existing: [UInt64: UInt64]) -> [UInt64: UInt64] {
        var result = existing
        for (key, target) in choices where key != target { result[key.usage] = target.usage }
        return result
    }

    func keyboards() -> [MappingKeyboard] {
        services().map(\.device).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func currentChoices(for id: UInt64) -> [KeyboardModifier: KeyboardModifier] {
        if let active = applied[id] { return active.choices }
        guard let device = services().first(where: { $0.device.id == id }) else { return [:] }
        return profile(for: device)?.choices ?? [:]
    }

    func remembers(_ id: UInt64) -> Bool {
        guard let device = services().first(where: { $0.device.id == id }) else { return false }
        return profile(for: device) != nil
    }

    func start() { updateReconnectTimer() }

    func apply(_ choices: [KeyboardModifier: KeyboardModifier], to id: UInt64, remember: Bool) -> String {
        guard let connection = services().first(where: { $0.device.id == id }) else {
            return "键盘已断开，请刷新列表。"
        }
        let changes = choices.filter { $0.key != $0.value }
        if remember && !changes.isEmpty && !connection.device.canRemember {
            return "设备标识缺失或重复。可关闭自动恢复后应用本次映射。"
        }
        let result: String
        do {
            guard let confirmed = try update(changes, on: connection, automatically: false) else {
                return "macOS 未确认映射。请检查输入监控权限与设备兼容性。"
            }
            result = confirmed
        } catch {
            applied.removeValue(forKey: id)
            reconnectAttempts[id] = 3
            return error.localizedDescription
        }
        reconnectAttempts[id] = 3
        if connection.device.canRemember, let identity = connection.identity {
            profiles.removeAll { $0.identity == identity }
            if remember && !changes.isEmpty { profiles.append(Profile(identity: identity, choices: changes)) }
            defaults.set(try? PropertyListEncoder().encode(profiles), forKey: Self.profilesKey)
            updateReconnectTimer()
        }
        return result + (remember && !changes.isEmpty ? " 已保存重连配置。" : "")
    }

    func restore(_ id: UInt64) -> String { apply([:], to: id, remember: false) }

    func stop() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        for connection in services() where applied[connection.device.id] != nil {
            _ = try? update([:], on: connection, automatically: false)
        }
    }

    private func profile(for connection: Connection) -> Profile? {
        guard connection.device.canRemember else { return nil }
        return profiles.first { $0.identity == connection.identity }
    }

    private func updateReconnectTimer() {
        if profiles.isEmpty {
            reconnectTimer?.invalidate()
            reconnectTimer = nil
            reconnectAttempts.removeAll()
        } else if reconnectTimer == nil {
            restoreConnectedProfiles()
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreConnectedProfiles() }
            }
            timer.tolerance = 0.25
            RunLoop.main.add(timer, forMode: .common)
            reconnectTimer = timer
        }
    }

    private func restoreConnectedProfiles() {
        let connections = services()
        let connectedIDs = Set(connections.map(\.device.id))
        applied = applied.filter { connectedIDs.contains($0.key) }
        reconnectAttempts = reconnectAttempts.filter { connectedIDs.contains($0.key) }
        for connection in connections {
            let id = connection.device.id
            let attempts = reconnectAttempts[id, default: 0]
            guard applied[id] == nil, attempts < 3, let profile = profile(for: connection) else { continue }
            do {
                let result = try update(profile.choices, on: connection, automatically: true)
                reconnectAttempts[id] = result == nil ? attempts + 1 : 3
            } catch {
                reconnectAttempts[id] = 3
            }
        }
    }

    private enum MappingError: LocalizedError {
        case changedElsewhere

        var errorDescription: String? { "映射已被系统或其他工具更改。请刷新后重新确认。" }
    }

    private func update(_ choices: [KeyboardModifier: KeyboardModifier], on connection: Connection,
                        automatically: Bool) throws -> String? {
        let id = connection.device.id
        let service = connection.service
        guard let live = read(service) else { return nil }
        if let previous = applied[id], live != previous.current { throw MappingError.changedElsewhere }
        let original = applied[id]?.original ?? live
        if automatically && Self.conflicts(choices, with: original) { throw MappingError.changedElsewhere }
        let desired = Self.plan(choices, over: original)
        if desired == live {
            if desired == original { return "没有需要恢复或变更的映射。" }
            applied[id] = Applied(original: original, current: desired, choices: choices)
            return "此设备已使用所选映射。"
        }
        guard write(desired, to: service) else { return nil }
        applied[id] = desired == original ? nil : Applied(original: original, current: desired, choices: choices)
        return desired == original ? "已恢复应用前的映射。" : "系统已确认此设备的新映射。"
    }

    nonisolated static func conflicts(_ choices: [KeyboardModifier: KeyboardModifier], with live: [UInt64: UInt64]) -> Bool {
        choices.contains { source, target in
            guard source != target, let existing = live[source.usage] else { return false }
            return existing != target.usage
        }
    }

    private func services() -> [Connection] {
        let items = IOHIDEventSystemClientCopyServices(client) as? [AnyObject] ?? []
        let connections: [Connection] = items.compactMap { item in
            guard CFGetTypeID(item) == IOHIDServiceClientGetTypeID() else { return nil }
            let service = item as! IOHIDServiceClient
            func property(_ key: String) -> AnyObject? { IOHIDServiceClientCopyProperty(service, key as CFString) }
            guard IOHIDServiceClientConformsTo(service, 1, 6) != 0,
                  (property("PrimaryUsagePage") as? NSNumber)?.intValue == 1,
                  (property("PrimaryUsage") as? NSNumber)?.intValue == 6,
                  (property("Built-In") as? NSNumber)?.boolValue != true,
                  let transport = property("Transport") as? String,
                  transport == "USB" || transport.hasPrefix("Bluetooth"),
                  let name = property("Product") as? String,
                  let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
            let identity = Self.identity(registryID: id.uint64Value, transport: transport,
                                         vendor: (property("VendorID") as? NSNumber)?.uint64Value ?? 0,
                                         product: (property("ProductID") as? NSNumber)?.uint64Value ?? 0,
                                         serial: property("SerialNumber") as? String,
                                         physicalID: property("PhysicalDeviceUniqueID") as? String)
            return Connection(device: MappingKeyboard(id: id.uint64Value, name: name, transport: transport),
                              service: service, identity: identity)
        }
        let identities = Dictionary(grouping: connections.compactMap(\.identity), by: { $0 })
        return connections.map { connection in
            var connection = connection
            if let identity = connection.identity { connection.device.canRemember = identities[identity]?.count == 1 }
            return connection
        }
    }

    private static func identity(registryID: UInt64, transport: String, vendor: UInt64, product: UInt64,
                                 serial: String?, physicalID: String?) -> KeyboardIdentity? {
        // Some HID event clients omit the identity fields that are available on their registry entry.
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
        defer { if entry != 0 { IOObjectRelease(entry) } }
        func property(_ key: String) -> String? {
            guard entry != 0 else { return nil }
            return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
        }
        return KeyboardIdentity(transport: transport, vendor: vendor, product: product,
                                serial: serial ?? property("SerialNumber"),
                                physicalID: physicalID ?? property("PhysicalDeviceUniqueID"))
    }

    private func read(_ service: IOHIDServiceClient) -> Rules? {
        guard let value = IOHIDServiceClientCopyProperty(service, Self.key) else { return [:] }
        guard let rows = value as? [[String: NSNumber]] else { return nil }
        var rules: Rules = [:]
        for row in rows {
            guard let source = row[Self.source], let destination = row[Self.destination] else { return nil }
            rules[source.uint64Value] = destination.uint64Value
        }
        return rules
    }

    private func write(_ rules: Rules, to service: IOHIDServiceClient) -> Bool {
        let rows = rules.sorted { $0.key < $1.key }.map {
            [Self.source: NSNumber(value: $0.key), Self.destination: NSNumber(value: $0.value)]
        }
        return IOHIDServiceClientSetProperty(service, Self.key, rows as CFArray) && read(service) == rules
    }
}
