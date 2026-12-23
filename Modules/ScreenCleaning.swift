import AppKit

@MainActor
final class ScreenCleaning: NSObject {
    private var panels: [NSPanel] = []
    private var timer: Timer?
    private var monitor: Any?

    func start() {
        guard panels.isEmpty, !NSScreen.screens.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        for screen in NSScreen.screens {
            let panel = Cover(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: true)
            panel.isReleasedWhenClosed = false
            panel.level = .screenSaver
            panel.backgroundColor = .black
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = makeView()
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        panels.first?.makeKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let escape = event.type == .keyDown && event.keyCode == 53
            MainActor.assumeIsolated { if escape { self?.stop() } }
            return nil
        }
        timer = .scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    private func makeView() -> NSView {
        let cover = NSView()
        let title = NSTextField(labelWithString: "屏幕清洁")
        title.textColor = .white
        title.font = .systemFont(ofSize: 25, weight: .semibold)
        let hint = NSTextField(labelWithString: "按 Esc 或等待 60 秒退出")
        hint.textColor = NSColor(white: 0.72, alpha: 1)
        let quit = NSButton(title: "退出清洁", target: self, action: #selector(stop))
        quit.bezelStyle = .rounded
        let stack = NSStackView(views: [title, hint, quit])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
        ])
        return cover
    }

    @objc func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    private final class Cover: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}
