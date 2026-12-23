import AppKit

enum ShelfDockEdge {
    case bottom, left, right

    static var current: Self {
        switch UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") {
        case "left": .left
        case "right": .right
        default: .bottom
        }
    }

    func dropTargetFrame(in visible: CGRect) -> CGRect {
        let size = CGSize(width: 80, height: 23)
        let y = visible.minY + 4
        switch self {
        case .bottom:
            return CGRect(x: visible.midX - size.width / 2, y: y, width: size.width, height: size.height)
        case .left:
            return CGRect(x: visible.minX + 4, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        case .right:
            return CGRect(x: visible.maxX - size.width - 4, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        }
    }
}

final class ShelfDropPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, preview: @escaping (NSScreen) -> Void, accept: @escaping ([URL]) -> Bool) {
        super.init(contentRect: ShelfDockEdge.current.dropTargetFrame(in: screen.visibleFrame),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone, .ignoresCycle]
        title = "文件暂存架拖放入口"
        let target = ShelfDropTarget(preview: { preview(screen) }, accept: accept)
        target.toolTip = "拖文件到这里，展开文件暂存架"
        contentView = target
    }
}

private final class ShelfDropTarget: NSVisualEffectView {
    private let preview: () -> Void
    private let accept: ([URL]) -> Bool

    init(preview: @escaping () -> Void, accept: @escaping ([URL]) -> Bool) {
        self.preview = preview
        self.accept = accept
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        material = .popover
        blendingMode = .behindWindow
        state = .active
        registerForDraggedTypes([.fileURL])
        let label = NSTextField(labelWithString: "拖到暂存架")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        preview()
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let incoming = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return !incoming.isEmpty && accept(incoming)
    }
}
