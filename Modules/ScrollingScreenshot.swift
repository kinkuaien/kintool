import AppKit
@preconcurrency import ScreenCaptureKit

struct ScrollingScreenshotState: Equatable {
    var active = false
    var hasImage = false
    var finishing = false
    var message: String?
}

struct ScrollingScreenshotResult {
    let image: CGImage
    let notice: String?
}

private actor ScrollingImageBuilder {
    private var image = ScrollingImage()

    func append(_ snapshot: CGImage) throws -> (ScrollingImage.Progress, Int) {
        try Task.checkCancellation()
        let progress = try image.add(snapshot)
        return (progress, image.height)
    }

    func result(notice: String?) throws -> ScrollingScreenshotResult {
        let note = notice ?? (image.acceptedCount == 1 ? "仅截取了首帧" : nil)
        return ScrollingScreenshotResult(image: try image.image(), notice: note)
    }
}

@MainActor
final class ScrollingScreenshot: NSObject {
    private var panel: NSPanel?
    private var statusLabel: NSTextField?
    private var finishButton: NSButton?
    private var sampler: Task<Void, Never>?
    private var builder: ScrollingImageBuilder?
    private var completion: ((Result<ScrollingScreenshotResult, Error>?) -> Void)?
    private(set) var state = ScrollingScreenshotState()

    @available(macOS 15.2, *)
    func begin(region: CaptureRegion, completion: @escaping (Result<ScrollingScreenshotResult, Error>?) -> Void) {
        guard !state.active else { return }
        guard region.rect.width >= 80, region.rect.height >= 60 else {
            completion(.failure(ScrollingImage.Failure.invalidFrame))
            return
        }
        guard let frame = region.connectedDisplay?.fullRect else {
            completion(.failure(Failure.displayChanged))
            return
        }
        self.completion = completion
        let builder = ScrollingImageBuilder()
        self.builder = builder
        state = ScrollingScreenshotState(active: true, message: "正在截取第一帧…")
        showControls(for: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancel),
                                                            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)

        sampler = Task { [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(300)
            do {
                while !Task.isCancelled {
                    let frame = try await SCScreenshotManager.captureImage(in: frame)
                    try Task.checkCancellation()
                    let (progress, height) = try await builder.append(frame)
                    try Task.checkCancellation()
                    guard let self else { return }
                    if progress == .limit {
                        self.preparePreview(notice: "已达到图片长度上限")
                        return
                    }
                    self.update(progress, height: height)
                    if clock.now >= deadline {
                        self.preparePreview(notice: "已达到 5 分钟上限")
                        return
                    }
                    try await clock.sleep(for: .milliseconds(310))
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if self.state.hasImage { self.preparePreview(notice: "屏幕截取中断，已保留已拼接部分") }
                else { self.complete(.failure(error)) }
            }
        }
    }

    @objc func finish() { preparePreview(notice: nil) }

    private func preparePreview(notice: String?) {
        guard let builder, state.hasImage, !state.finishing else { return }
        state.finishing = true
        state.message = "正在生成长截图…"
        panel?.orderOut(nil)
        sampler?.cancel()
        sampler = Task { [weak self] in
            let result: Result<ScrollingScreenshotResult, Error>
            do { result = .success(try await builder.result(notice: notice)) }
            catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            self?.complete(result)
        }
    }

    @objc func cancel() { complete(nil) }

    @objc private func displayChanged() {
        if state.hasImage { preparePreview(notice: "显示器配置已更改，已保留已拼接部分") }
        else if state.active { complete(.failure(Failure.displayChanged)) }
    }

    private func complete(_ result: Result<ScrollingScreenshotResult, Error>?) {
        guard let callback = completion else { return }
        completion = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        sampler?.cancel()
        sampler = nil
        builder = nil
        panel?.close()
        panel = nil
        statusLabel = nil
        finishButton = nil
        state = ScrollingScreenshotState()
        callback(result)
    }

    private func update(_ progress: ScrollingImage.Progress, height: Int) {
        state.hasImage = true
        let currentHeight = "已拼接至 \(height) 像素"
        switch progress {
        case .firstFrame, .appended, .unchanged:
            state.message = currentHeight + "，请缓慢向下滚动"
        case .reversed:
            state.message = "已回滚。回到上次拼接末端后继续"
        case .unmatched:
            state.message = "未对齐。请回滚一点，让前后画面保留重叠"
        case .limit: return
        }
        statusLabel?.stringValue = state.message ?? ""
        finishButton?.isEnabled = true
    }

    private func showControls(for frame: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let target = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                            width: frame.width, height: frame.height)
        guard let position = Self.controlsFrame(outside: target, in: NSScreen.screens.map(\.visibleFrame)) else { return }

        let panel = NSPanel(contentRect: position, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "滚动长截图"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(position, display: false)

        let status = NSTextField(labelWithString: state.message ?? "")
        status.lineBreakMode = .byTruncatingTail
        status.setAccessibilityLabel("拼接状态")
        let done = NSButton(title: "结束并预览", target: self, action: #selector(finish))
        done.isEnabled = false
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        let buttons = NSStackView(views: [cancel, done])
        buttons.spacing = 8
        let content = NSStackView(views: [status, buttons])
        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 6
        content.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        panel.contentView = content
        self.panel = panel
        statusLabel = status
        finishButton = done
        panel.orderFrontRegardless()
    }

    nonisolated static func controlsFrame(outside area: CGRect, in screens: [CGRect]) -> CGRect? {
        let width: CGFloat = 360
        let height: CGFloat = 104
        let gap: CGFloat = 10
        for screen in screens {
            let visible = screen.insetBy(dx: gap, dy: gap)
            guard visible.width >= width, visible.height >= height else { continue }
            let x = min(max(area.midX - width / 2, visible.minX), visible.maxX - width)
            let y = min(max(area.midY - height / 2, visible.minY), visible.maxY - height)
            for origin in [
                CGPoint(x: x, y: area.maxY + gap),
                CGPoint(x: x, y: area.minY - gap - height),
                CGPoint(x: area.maxX + gap, y: y),
                CGPoint(x: area.minX - gap - width, y: y),
                CGPoint(x: visible.minX, y: visible.midY - height / 2),
            ] {
                let frame = CGRect(x: origin.x, y: origin.y, width: width, height: height)
                if visible.contains(frame), !area.intersects(frame) { return frame }
            }
        }
        return nil
    }

    private enum Failure: LocalizedError {
        case displayChanged
        var errorDescription: String? { "显示器已断开或分辨率发生变化，请重新选区。" }
    }
}
