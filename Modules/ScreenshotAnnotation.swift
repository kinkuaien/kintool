import AppKit
import CoreText

enum AnnotationTool: Int, CaseIterable {
    case rectangle, arrow, pen, text, eyedropper

    var title: String {
        switch self {
        case .rectangle: "矩形"
        case .arrow: "箭头"
        case .pen: "画笔"
        case .text: "文字"
        case .eyedropper: "取色"
        }
    }
}

struct ScreenshotMark {
    var tool: AnnotationTool
    var points: [CGPoint]
    var color: CGColor
    var width: CGFloat
    var text: String = ""

    func draw(in context: CGContext) {
        guard let start = points.first, let end = points.last else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch tool {
        case .rectangle:
            let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                              width: abs(end.x - start.x), height: abs(end.y - start.y))
            context.stroke(rect)
        case .arrow:
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return }
            let head = min(max(width * 4, 10), length * 0.6)
            let angle = atan2(dy, dx)
            context.move(to: start)
            context.addLine(to: end)
            for offset in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                context.move(to: end)
                context.addLine(to: CGPoint(x: end.x - head * cos(angle + offset),
                                            y: end.y - head * sin(angle + offset)))
            }
            context.strokePath()
        case .pen:
            if points.count == 1 || points.allSatisfy({ $0 == start }) {
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: start.x - width / 2, y: start.y - width / 2,
                                               width: width, height: width))
            } else {
                context.addLines(between: points)
                context.strokePath()
            }
        case .text:
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, width * 6, nil)
            let label = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ])
            let line = CTLineCreateWithAttributedString(label)
            var ascent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, nil, nil)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: start.x, y: start.y - ascent)
            CTLineDraw(line, context)
        case .eyedropper:
            break
        }
    }
}

enum ScreenshotAnnotation {
    static func render(_ image: CGImage, marks: [ScreenshotMark]) -> CGImage? {
        guard !marks.isEmpty else { return image }
        guard let context = bitmap(width: image.width, height: image.height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        marks.forEach { $0.draw(in: context) }
        return context.makeImage()
    }

    static func hex(at point: CGPoint, in image: CGImage) -> String? {
        guard point.x >= 0, point.y >= 0,
              point.x < CGFloat(image.width), point.y < CGFloat(image.height),
              let pixel = image.cropping(to: CGRect(x: Int(point.x), y: image.height - 1 - Int(point.y),
                                                    width: 1, height: 1)),
              let context = bitmap(width: 1, height: 1),
              let data = context.data else { return nil }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        let alpha = Int(rgba[3])
        guard alpha > 0 else { return nil }
        func channel(_ index: Int) -> Int { min(255, (Int(rgba[index]) * 255 + alpha / 2) / alpha) }
        return String(format: "#%02X%02X%02X", channel(0), channel(1), channel(2))
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: colorSpace, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                         CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

private final class AnnotationCanvas: NSView {
    let image: CGImage
    var tool = AnnotationTool.rectangle {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var color = NSColor.systemRed
    var lineWidth: CGFloat = 4
    var text: () -> String = { "" }
    var sampled: (String?) -> Void = { _ in }
    var changed: () -> Void = {}
    private(set) var marks: [ScreenshotMark] = []
    private var draft: ScreenshotMark?

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityLabel("标注画布")
    }

    required init?(coder: NSCoder) { nil }

    private var imageRect: CGRect {
        let area = bounds.insetBy(dx: 16, dy: 16)
        let ratio = min(area.width / CGFloat(image.width), area.height / CGFloat(image.height))
        let width = CGFloat(image.width) * ratio
        let height = CGFloat(image.height) * ratio
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        guard !rect.isEmpty else { return }
        context.setFillColor(NSColor.controlBackgroundColor.cgColor)
        context.fill(rect)
        context.draw(image, in: rect)
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / CGFloat(image.width), y: rect.height / CGFloat(image.height))
        marks.forEach { $0.draw(in: context) }
        draft?.draw(in: context)
        context.restoreGState()
    }

    override func resetCursorRects() {
        let rect = imageRect
        guard !rect.isEmpty else { return }
        addCursorRect(rect, cursor: tool == .text ? .iBeam : .crosshair)
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard imageRect.contains(location), let point = imagePoint(location) else { return }
        window?.makeFirstResponder(self)
        if tool == .eyedropper {
            let source = ScreenshotAnnotation.render(image, marks: marks)
            sampled(source.flatMap { ScreenshotAnnotation.hex(at: point, in: $0) })
            return
        }
        guard let stroke = color.usingColorSpace(.sRGB)?.cgColor else { return }
        let scale = CGFloat(image.width) / imageRect.width
        let width = max(1, lineWidth * scale)
        var mark = ScreenshotMark(tool: tool, points: [point], color: stroke, width: width)
        if tool == .text {
            mark.text = text().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mark.text.isEmpty else { return }
            marks.append(mark)
            changed()
        } else {
            draft = mark
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        updateDraft(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        updateDraft(with: event)
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .pen || mark.points.first != mark.points.last {
            marks.append(mark)
            changed()
        }
        needsDisplay = true
    }

    func undoMark() {
        guard !marks.isEmpty else { return }
        marks.removeLast()
        changed()
        needsDisplay = true
    }

    private func updateDraft(with event: NSEvent) {
        guard let point = imagePoint(convert(event.locationInWindow, from: nil)), let tool = draft?.tool else { return }
        if tool == .pen {
            if draft?.points.last != point { draft?.points.append(point) }
        } else if let start = draft?.points.first {
            draft?.points = [start, point]
        }
        needsDisplay = true
    }

    private func imagePoint(_ location: CGPoint) -> CGPoint? {
        let rect = imageRect
        guard !rect.isEmpty else { return nil }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        return CGPoint(x: min(width.nextDown, max(0, (location.x - rect.minX) / rect.width * width)),
                       y: min(height.nextDown, max(0, (location.y - rect.minY) / rect.height * height)))
    }
}

final class ScreenshotEditor: NSWindowController, NSWindowDelegate {
    private let canvas: AnnotationCanvas
    private let textField = NSTextField(string: "")
    private let undo = NSButton(title: "撤销", target: nil, action: nil)
    private let hex = NSButton(title: "复制色值", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var canvasTop: NSLayoutConstraint?
    var closed: (() -> Void)?

    init(image: CGImage, title: String) {
        canvas = AnnotationCanvas(image: image)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "截图标注 · " + title
        window.minSize = NSSize(width: 690, height: 340)
        window.delegate = self
        window.isReleasedWhenClosed = false

        let tools = NSSegmentedControl(labels: AnnotationTool.allCases.map(\.title), trackingMode: .selectOne,
                                       target: self, action: #selector(changeTool(_:)))
        tools.selectedSegment = AnnotationTool.rectangle.rawValue
        tools.setAccessibilityLabel("标注工具")
        let colors = NSColorWell()
        colors.color = canvas.color
        colors.target = self
        colors.action = #selector(changeColor(_:))
        colors.setAccessibilityLabel("标注颜色")
        let width = NSPopUpButton()
        for (label, value) in [("细", 2), ("中", 4), ("粗", 7)] {
            width.addItem(withTitle: label)
            width.lastItem?.tag = value
        }
        width.selectItem(withTag: Int(canvas.lineWidth))
        width.target = self
        width.action = #selector(changeWidth(_:))
        width.setAccessibilityLabel("线宽与文字大小")

        textField.placeholderString = "输入文字，然后在图片上点击"
        textField.setAccessibilityLabel("标注文字")
        textField.isHidden = true
        undo.target = self
        undo.action = #selector(undoMark)
        undo.isEnabled = false
        undo.keyEquivalent = "z"
        undo.keyEquivalentModifierMask = .command
        hex.target = self
        hex.action = #selector(copyHex)
        hex.isHidden = true
        hex.isEnabled = false
        let copy = NSButton(title: "复制图片", target: self, action: #selector(copyImage))
        let save = NSButton(title: "导出 PNG…", target: self, action: #selector(saveImage))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        status.stringValue = "\(image.width) × \(image.height) 像素"
        status.textColor = .secondaryLabelColor
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let root = NSView()
        window.contentView = root
        canvas.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(canvas)
        let bottom = NSStackView(views: [status, hex, copy, save])
        bottom.orientation = .horizontal
        bottom.alignment = .centerY
        bottom.spacing = 10
        let toolbar: [(NSView, CGFloat, CGFloat)] = [
            (tools, 252, 26), (colors, 44, 25), (width, 66, 26), (undo, 64, 26),
        ]
        var previous: NSView?
        for (control, controlWidth, controlHeight) in toolbar {
            control.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: previous?.trailingAnchor ?? root.leadingAnchor,
                                                 constant: previous == nil ? 14 : 10),
                control.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 27),
                control.widthAnchor.constraint(equalToConstant: controlWidth),
                control.heightAnchor.constraint(equalToConstant: controlHeight),
            ])
            previous = control
        }
        for view in [textField, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let canvasTop = canvas.topAnchor.constraint(equalTo: root.topAnchor, constant: 50)
        self.canvasTop = canvasTop
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: tools.leadingAnchor),
            textField.topAnchor.constraint(equalTo: root.topAnchor, constant: 47),
            textField.widthAnchor.constraint(equalToConstant: 280),
            textField.heightAnchor.constraint(equalToConstant: 24),
            canvasTop,
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            canvas.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: tools.leadingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            bottom.heightAnchor.constraint(equalToConstant: 26),
        ])
        canvas.text = { [weak self] in self?.textField.stringValue ?? "" }
        canvas.sampled = { [weak self] value in
            guard let self else { return }
            self.hex.title = value.map { "复制 \($0)" } ?? "复制色值"
            self.hex.isEnabled = value != nil
            self.status.stringValue = value ?? "此像素没有可取的颜色"
            self.sampledHex = value
        }
        canvas.changed = { [weak self] in
            guard let self else { return }
            self.undo.isEnabled = !self.canvas.marks.isEmpty
            self.clearSample()
        }
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    private var sampledHex: String?

    private func clearSample() {
        sampledHex = nil
        hex.title = "复制色值"
        hex.isEnabled = false
        status.stringValue = "\(canvas.image.width) × \(canvas.image.height) 像素"
    }

    func windowWillClose(_ notification: Notification) { closed?() }

    @objc private func changeTool(_ control: NSSegmentedControl) {
        guard let tool = AnnotationTool(rawValue: control.selectedSegment) else { return }
        canvas.tool = tool
        textField.isHidden = tool != .text
        canvasTop?.constant = tool == .text ? 77 : 50
        hex.isHidden = tool != .eyedropper
        clearSample()
        if tool == .text { window?.makeFirstResponder(textField) }
        if tool == .eyedropper { status.stringValue = "点击图片取色" }
    }

    @objc private func changeColor(_ sender: NSColorWell) { canvas.color = sender.color }
    @objc private func changeWidth(_ sender: NSPopUpButton) { canvas.lineWidth = CGFloat(sender.selectedTag()) }
    @objc private func undoMark() {
        if let editor = textField.currentEditor(), window?.currentEvent?.type == .keyDown {
            editor.undoManager?.undo()
        } else {
            canvas.undoMark()
        }
    }

    @objc private func copyHex() {
        guard let sampledHex else { return }
        let board = NSPasteboard.general
        board.clearContents()
        let copied = board.setString(sampledHex, forType: .string)
        status.stringValue = copied ? "已复制 \(sampledHex)" : "无法复制色值"
    }

    @objc private func copyImage() {
        do {
            let data = try png()
            let board = NSPasteboard.general
            board.clearContents()
            status.stringValue = board.setData(data, forType: .png) ? "已复制图片" : "无法复制图片"
        } catch {
            status.stringValue = error.localizedDescription
        }
    }

    @objc private func saveImage() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "标注截图.png"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                try self.png().write(to: url, options: .atomic)
                self.status.stringValue = "已导出 \(url.lastPathComponent)"
            } catch {
                self.status.stringValue = error.localizedDescription
            }
        }
    }

    private func png() throws -> Data {
        guard let image = ScreenshotAnnotation.render(canvas.image, marks: canvas.marks) else {
            throw ImageError.invalidImage
        }
        return try ScreenshotImage.png(image)
    }
}
