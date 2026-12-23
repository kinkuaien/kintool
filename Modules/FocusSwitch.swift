import AppKit
import ApplicationServices

@MainActor
enum FocusSwitch {
    static func toggleFromClock() -> Bool {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), let point = clockPosition(),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else { return false }
        down.flags = .maskAlternate
        up.flags = .maskAlternate
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func clockPosition() -> CGPoint? {
        for id in ["com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.systemuiserver"] {
            for owner in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                let app = AXUIElementCreateApplication(owner.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.15)
                guard let extras = attribute("AXExtrasMenuBar", on: app),
                      CFGetTypeID(extras) == AXUIElementGetTypeID() else { continue }
                let menuBar = extras as! AXUIElement
                if let clock = findClock(in: menuBar, depth: 3), let frame = frame(of: clock),
                   frame.width > 0, frame.height > 0 {
                    let point = CGPoint(x: frame.midX, y: frame.midY)
                    if NSScreen.screens.contains(where: { screen in
                        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                        else { return false }
                        return CGDisplayBounds(number.uint32Value).contains(point)
                    }), isVisibleClock(at: point) { return point }
                }
            }
        }
        return nil
    }

    private static func isVisibleClock(at point: CGPoint) -> Bool {
        var hit: AXUIElement?
        let desktop = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(desktop, 0.15)
        guard AXUIElementCopyElementAtPosition(desktop, Float(point.x), Float(point.y), &hit) == .success
        else { return false }
        for _ in 0..<4 {
            guard let element = hit else { return false }
            if (attribute(kAXIdentifierAttribute, on: element) as? String) == "com.apple.menuextra.clock" {
                return true
            }
            guard let parent = attribute(kAXParentAttribute, on: element),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            hit = (parent as! AXUIElement)
        }
        return false
    }

    private static func findClock(in element: AXUIElement, depth: Int) -> AXUIElement? {
        if (attribute(kAXIdentifierAttribute, on: element) as? String) == "com.apple.menuextra.clock" {
            return element
        }
        guard depth > 0, let children = attribute(kAXChildrenAttribute, on: element) as? [AXUIElement] else { return nil }
        for child in children {
            if let clock = findClock(in: child, depth: depth - 1) { return clock }
        }
        return nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        if let raw = attribute("AXFrame", on: element), CFGetTypeID(raw) == AXValueGetTypeID() {
            var frame = CGRect.zero
            if AXValueGetValue(raw as! AXValue, .cgRect, &frame) { return frame }
        }
        guard let position = attribute(kAXPositionAttribute, on: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute, on: element), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func attribute(_ name: String, on element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
