import AppKit

struct FixedScreenshotSize: Codable, Equatable {
    static let allowed = 8...16_384
    static let standard = Self(width: 640, height: 360)
    private static let key = "fixedScreenshotSize"

    let width: Int
    let height: Int

    var size: CGSize { CGSize(width: width, height: height) }
    var isValid: Bool { Self.allowed.contains(width) && Self.allowed.contains(height) }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.isValid else { return .standard }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        guard isValid, let data = try? PropertyListEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func fits(_ display: CGSize) -> Bool { isValid && size.width <= display.width && size.height <= display.height }

    func rect(centeredAt center: CGPoint, inside display: CGSize) -> CGRect? {
        guard fits(display), center.x.isFinite, center.y.isFinite else { return nil }
        let x = min(max(0, (center.x - size.width / 2).rounded()), (display.width - size.width).rounded(.down))
        let y = min(max(0, (center.y - size.height / 2).rounded()), (display.height - size.height).rounded(.down))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

struct CaptureRegion: Codable {
    let displayUUID: String
    let displaySize: CGSize
    let rect: CGRect

    init?(displayUUID: String, displaySize: CGSize, from start: CGPoint, to end: CGPoint) {
        let proposed = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                              width: abs(end.x - start.x), height: abs(end.y - start.y))
        let bounds = CGRect(origin: .zero, size: displaySize)
        let clipped = proposed.integral.intersection(bounds)
        guard Self.valid(clipped, inside: bounds) else { return nil }
        self.displayUUID = displayUUID
        self.displaySize = displaySize
        rect = clipped
    }

    func screenRect(displayOrigin: CGPoint, currentSize: CGSize) -> CGRect? {
        guard currentSize == displaySize, Self.valid(rect, inside: CGRect(origin: .zero, size: currentSize)) else { return nil }
        return rect.offsetBy(dx: displayOrigin.x, dy: displayOrigin.y)
    }

    @MainActor var connectedDisplay: (id: CGDirectDisplayID, fullRect: CGRect)? {
        for screen in NSScreen.screens {
            guard let id = Self.displayID(screen), Self.uuid(id) == displayUUID,
                  let fullRect = screenRect(displayOrigin: CGDisplayBounds(id).origin, currentSize: screen.frame.size)
            else { continue }
            return (id, fullRect)
        }
        return nil
    }

    fileprivate static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    fileprivate static func uuid(_ display: CGDirectDisplayID) -> String? {
        guard let id = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, id) as String
    }

    private static func valid(_ rect: CGRect, inside bounds: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.width >= 8 && rect.height >= 8 && bounds.contains(rect)
    }
}

@MainActor
final class CaptureRegionPicker: NSObject {
    enum Purpose: Equatable {
        case screenshot, fixedScreenshot(FixedScreenshotSize), video, scrollingScreenshot

        var title: String {
            switch self {
            case .screenshot: "选择截图区域"
            case .fixedScreenshot: "选择固定尺寸截图位置"
            case .video: "选择录屏区域"
            case .scrollingScreenshot: "选择要滚动的正文区域"
            }
        }
    }

    private var panels: [RegionPanel] = []
    private var completion: ((CaptureRegion?) -> Void)?
    private var previousApp: NSRunningApplication?
    private var pending: DispatchWorkItem?
    private(set) var purpose: Purpose?

    var isActive: Bool { completion != nil }

    func show(_ purpose: Purpose, completion: @escaping (CaptureRegion?) -> Void) {
        guard !isActive else { return }
        self.purpose = purpose
        self.completion = completion
        previousApp = NSWorkspace.shared.frontmostApplication
        let fixedSize: FixedScreenshotSize?
        if case let .fixedScreenshot(size) = purpose { fixedSize = size } else { fixedSize = nil }

        for screen in NSScreen.screens {
            if let fixedSize, !fixedSize.fits(screen.frame.size) { continue }
            guard let id = CaptureRegion.displayID(screen), let uuid = CaptureRegion.uuid(id) else { continue }
            let panel = RegionPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.hasShadow = false
            panel.backgroundColor = .clear
            panel.title = purpose.title
            panel.isReleasedWhenClosed = false
            let overlay = RegionSelectionView(title: panel.title, uuid: uuid, size: screen.frame.size, fixedSize: fixedSize) { [weak self] result in
                if let result { self?.accept(result) } else { self?.cancel() }
            }
            panel.contentView = overlay
            panel.acceptsMouseMovedEvents = fixedSize != nil
            panel.initialFirstResponder = overlay
            if screen.frame.contains(NSEvent.mouseLocation) {
                overlay.preview(at: panel.convertPoint(fromScreen: NSEvent.mouseLocation))
            }
            panels.append(panel)
        }

        guard !panels.isEmpty else { cancel(); return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cancel), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancel),
                                                            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        for panel in panels { panel.orderFrontRegardless() }
        let key = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels[0]
        key.makeKeyAndOrderFront(nil)
    }

    @objc func cancel() {
        guard let completed = completion else { return }
        pending?.cancel()
        closePanels()
        reset()
        completed(nil)
    }

    private func accept(_ region: CaptureRegion) {
        guard pending == nil else { return }
        closePanels()
        // Wait for the overlay to leave the display before taking the first frame.
        let work = DispatchWorkItem { [weak self] in
            guard let self, let completed = self.completion else { return }
            self.reset()
            completed(region)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func closePanels() {
        guard !panels.isEmpty else { return }
        panels.forEach { $0.close() }
        panels.removeAll()
        if let previousApp, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSRunningApplication.current.isActive {
            previousApp.activate(options: [])
        }
    }

    private func reset() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        pending = nil
        previousApp = nil
        purpose = nil
        completion = nil
    }
}

private final class RegionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class RegionSelectionView: NSView {
    private let uuid: String
    private let size: CGSize
    private let completed: (CaptureRegion?) -> Void
    private let instructions: String
    private let fixedSize: FixedScreenshotSize?
    private var pointerArea: NSTrackingArea?
    private var start: CGPoint?
    private var selection: CGRect = .zero

    init(title: String, uuid: String, size: CGSize, fixedSize: FixedScreenshotSize?,
         completed: @escaping (CaptureRegion?) -> Void) {
        self.uuid = uuid
        self.size = size
        self.fixedSize = fixedSize
        self.completed = completed
        instructions = title + (fixedSize == nil ? "  ·  拖动选取" : "  ·  移动定位，点击截取") + "  ·  Esc 取消"
        super.init(frame: CGRect(origin: .zero, size: size))
        setAccessibilityLabel(instructions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        guard fixedSize != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    func preview(at windowPoint: CGPoint) {
        guard let fixedSize else { return }
        selection = fixedSize.rect(centeredAt: convert(windowPoint, from: nil), inside: size) ?? .zero
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { preview(at: event.locationInWindow) }
    override func mouseEntered(with event: NSEvent) { preview(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) {
        if fixedSize != nil {
            selection = .zero
            needsDisplay = true
        }
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if fixedSize != nil {
            preview(at: event.locationInWindow)
            return
        }
        start = point(event)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        selection = CaptureRegion(displayUUID: uuid, displaySize: size, from: start, to: point(event))?.rect ?? .zero
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let fixedSize {
            guard bounds.contains(point(event)),
                  let rect = fixedSize.rect(centeredAt: point(event), inside: size),
                  let region = CaptureRegion(displayUUID: uuid, displaySize: size, from: rect.origin,
                                             to: CGPoint(x: rect.maxX, y: rect.maxY)) else { return }
            completed(region)
            return
        }
        guard let start else { return }
        self.start = nil
        if let region = CaptureRegion(displayUUID: uuid, displaySize: size, from: start, to: point(event)) {
            completed(region)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { completed(nil) } else { super.keyDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) { completed(nil) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.black.withAlphaComponent(0.44).cgColor)
        context.fill(bounds)
        if !selection.isEmpty {
            context.clear(selection)
            context.setBlendMode(.normal)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1.5)
            context.stroke(selection.insetBy(dx: -1, dy: -1))
        }
        context.setBlendMode(.normal)
        let dimensions = "\(Int(selection.width)) × \(Int(selection.height)) 点"
        let badgeText = selection.isEmpty ? instructions : (fixedSize != nil ? dimensions + "  ·  点击截取  ·  Esc 取消" : dimensions)
        let badge = badgeText as NSString
        let attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white,
                                                        .font: NSFont.systemFont(ofSize: 14, weight: .medium)]
        let textSize = badge.size(withAttributes: attributes)
        let background = CGRect(x: bounds.midX - textSize.width / 2 - 10, y: 46,
                                width: textSize.width + 20, height: textSize.height + 12)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: background, xRadius: 8, yRadius: 8).fill()
        badge.draw(at: CGPoint(x: background.minX + 10, y: background.minY + 6), withAttributes: attributes)
    }
}
