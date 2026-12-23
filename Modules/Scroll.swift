import AppKit
final class ScrollController {
    var multiplier = 1.0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult
    func start() -> Bool {
        if let tap, CFMachPortIsValid(tap) {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        stop()
        let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                let controller = Unmanaged<ScrollController>.fromOpaque(context!).takeUnretainedValue()
                switch type {
                case .tapDisabledByTimeout, .tapDisabledByUserInput:
                    if let tap = controller.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                case .scrollWheel:
                    transformScroll(event, by: controller.multiplier)
                default:
                    break
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }

        tap = port
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }
}

func transformScroll(_ event: CGEvent, by multiplier: Double) {
    guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }

    let line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
    let pixels = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)

    func scaled(_ value: Int64) -> Int64 {
        let result = (Double(value) * multiplier).rounded()
        return Int64(max(Double(Int32.min), min(Double(Int32.max), result)))
    }

    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: scaled(line))
    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixed * multiplier)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: scaled(pixels))
}

