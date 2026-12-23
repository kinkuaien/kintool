import AppKit
import IOKit
import IOKit.pwr_mgt

struct LidSleepStatus: Equatable {
    let closed: Bool
    let sleepsOnClose: Bool?

    static func read() -> Self? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }

        func value(_ key: String) -> Bool? {
            IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
        }

        guard let closed = value(kAppleClamshellStateKey) else { return nil }
        return Self(closed: closed, sleepsOnClose: value(kAppleClamshellCausesSleepKey))
    }

    var title: String { closed ? "盖板已合上" : "盖板已打开" }

    var detail: String {
        guard let sleepsOnClose else { return "系统未报告合盖休眠策略。" }
        return sleepsOnClose ? "系统报告当前合盖会休眠。" : "系统报告当前未启用合盖休眠条件。"
    }
}
