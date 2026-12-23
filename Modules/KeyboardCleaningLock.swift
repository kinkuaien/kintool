import AppKit
import Carbon

@MainActor
final class KeyboardCleaningLock {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    var active: Bool { tap != nil }

    func start() -> Bool {
        if active { return true }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, opaque in
                guard let opaque else { return Unmanaged.passUnretained(event) }
                let lock = Unmanaged<KeyboardCleaningLock>.fromOpaque(opaque).takeUnretainedValue()
                let escape = type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == kVK_Escape
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput || escape {
                    DispatchQueue.main.async { [weak lock] in lock?.stop() }
                    return escape ? nil : Unmanaged.passUnretained(event)
                }
                return nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        let timer = Timer(timeInterval: 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }
}
