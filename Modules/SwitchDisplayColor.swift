import Foundation
import ObjectiveC

enum SwitchDisplayColor {
    case nightShift, trueTone

    private static let framework = Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")

    var title: String { self == .nightShift ? "夜览" : "原彩显示" }

    private var client: NSObject? {
        guard #available(macOS 13, *), Self.framework?.load() == true else { return nil }
        let name = self == .nightShift ? "CBBlueLightClient" : "CBTrueToneClient"
        return (NSClassFromString(name) as? NSObject.Type)?.init()
    }

    private func boolean(_ object: NSObject, _ name: String) -> Bool? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let method = object.method(for: selector) else { return nil }
        return unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector) -> Bool).self)(object, selector)
    }

    func status() -> Bool? {
        guard let client else { return nil }
        return status(of: client)
    }

    private func status(of client: NSObject) -> Bool? {
        if self == .trueTone {
            guard boolean(client, "available") == true else { return nil }
            return boolean(client, "enabled")
        }

        let selector = NSSelectorFromString("getBlueLightStatus:")
        guard let cls = object_getClass(client),
              let info = class_getInstanceMethod(cls, selector),
              let encoding = method_getTypeEncoding(info),
              let method = client.method(for: selector) else { return nil }
        let signature = String(cString: encoding)
        guard signature.contains("^{?=BBBi{?={?=ii}{?=ii}}Q"),
              signature.utf8.count < 48 else { return nil }
        // The identified ABI has a leading active byte followed by the enabled byte.
        // Space for the trailing availability and alignment used by current macOS.
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        let read = unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool).self)
        guard read(client, selector, buffer) else { return nil }
        return buffer.load(fromByteOffset: 1, as: UInt8.self) != 0
    }

    func toggle() -> Bool {
        guard let client, let current = status(of: client) else { return false }
        let selector = NSSelectorFromString("setEnabled:")
        guard client.responds(to: selector), let method = client.method(for: selector) else { return false }
        let set = unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector, Bool) -> Bool).self)
        return set(client, selector, !current)
    }
}
