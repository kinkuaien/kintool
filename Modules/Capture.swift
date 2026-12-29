import AppKit
import ImageIO
import UniformTypeIdentifiers

private enum CaptureImageAction { case ocr, pin, annotate }

extension Toolkit {
    @objc func takeScreenshot(_ item: NSMenuItem) {
        guard let options = item.representedObject as? [String], options.count == 2 else { return }
        startScreenshot(mode: options[0], destination: options[1])
    }

    var lastScreenshotRegion: CaptureRegion? {
        guard let data = UserDefaults.standard.data(forKey: "lastScreenshotRegion") else { return nil }
        return try? PropertyListDecoder().decode(CaptureRegion.self, from: data)
    }

    var captureActive: Bool { capture != nil || captureRegionPicker.isActive || scrollingScreenshot.state.active || windowCaptureDelay != nil }

    @objc func beginScrollingScreenshot() {
        guard #available(macOS 15.2, *), !captureActive, !videoPhase.isSelecting, NSApp.modalWindow == nil else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showMessage("滚动长截图需要屏幕录制权限",
                        "在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 kintool 后重新开始。")
            return
        }
        captureRegionPicker.show(.scrollingScreenshot) { [weak self] region in
            guard let self, let region else { return }
            self.scrollingScreenshot.begin(region: region) { [weak self] result in
                guard let self, let result else { return }
                switch result {
                case .success(let output):
                    let title = output.notice.map { "滚动长截图（" + $0 + "）" } ?? "滚动长截图"
                    self.openScreenshotEditor(output.image, title: title)
                case .failure(let error): self.showMessage("无法生成滚动长截图", error.localizedDescription)
                }
            }
        }
    }

    @objc func previewScrollingScreenshot() { scrollingScreenshot.finish() }

    @objc func cancelScrollingScreenshot() {
        if captureRegionPicker.purpose == .scrollingScreenshot { captureRegionPicker.cancel() }
        else { scrollingScreenshot.cancel() }
    }

    func captureWindowUnderCursor(destination: String = "clipboard", afterDelay: Bool = false) {
        guard !captureActive, !videoPhase.isSelecting, NSApp.modalWindow == nil else { return }
        guard afterDelay else {
            capturePointedWindow(destination: destination)
            return
        }
        windowCaptureDelay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard let self else { return }
            self.windowCaptureDelay = nil
            guard NSApp.modalWindow == nil, !self.captureActive, !self.videoPhase.isSelecting else { return }
            self.capturePointedWindow(destination: destination)
        }
    }

    private func capturePointedWindow(destination: String) {
        guard let id = WindowScreenshot.windowUnderCursor() else {
            showMessage("光标下没有可截取的窗口", "将光标移到一个已经打开的应用窗口内，再次截取。")
            return
        }
        runScreenshot(mode: "pointed-window", destination: destination, windowID: id)
    }

    func startScreenshot(mode: String, destination: String) {
        guard !captureActive, !videoPhase.isSelecting, NSApp.modalWindow == nil else { return }
        switch mode {
        case "pointed-window":
            captureWindowUnderCursor(destination: destination, afterDelay: true)
        case "region", "fixed-region":
            var purpose = CaptureRegionPicker.Purpose.screenshot
            if mode == "fixed-region" {
                let size = FixedScreenshotSize.load()
                guard NSScreen.screens.contains(where: { size.fits($0.frame.size) }) else {
                    showMessage("固定选区放不进当前显示器",
                                "在「截图与贴图 → 固定尺寸截图」缩小宽度或高度，再重新截图。")
                    return
                }
                purpose = .fixedScreenshot(size)
            }
            captureRegionPicker.show(purpose) { [weak self] region in
                guard let self, let region else { return }
                self.runScreenshot(mode: "region", destination: destination, region: region, remember: true)
            }
        case "last-region":
            guard let region = lastScreenshotRegion else {
                showMessage("还没有保存的截图选区", "先进行一次区域截图。")
                return
            }
            runScreenshot(mode: mode, destination: destination, region: region)
        default:
            runScreenshot(mode: mode, destination: destination)
        }
    }

    private func runScreenshot(mode: String, destination: String, region: CaptureRegion? = nil,
                               windowID: CGWindowID? = nil, remember: Bool = false) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        var arguments = ["-x", "-t", "png"]
        if let region {
            guard let frame = region.connectedDisplay?.fullRect else {
                showMessage("截图选区不可用", "显示器已断开或分辨率已更改。请重新选择截图区域。")
                return
            }
            arguments += ["-R", [frame.minX, frame.minY, frame.width, frame.height].map { String(Int($0)) }.joined(separator: ",")]
        } else if let windowID {
            arguments += ["-l", String(windowID), "-o"]
        } else {
            switch mode {
            case "window": arguments += ["-i", "-w", "-o"]
            case "delay": arguments += ["-m", "-T", "5"]
            default: arguments += ["-m"]
            }
        }
        var temporary: URL?
        var output: URL?
        if destination == "clipboard" && region == nil && windowID == nil {
            arguments += ["-c"]
        } else {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                showMessage("无法准备截图", error.localizedDescription)
                return
            }
            temporary = directory
            output = directory.appendingPathComponent("capture.png")
        }
        if let output { arguments.append(output.path) }
        process.arguments = arguments
        process.terminationHandler = { [weak self, temporary, output] completed in
            let failed = completed.terminationStatus != 0
            let fileResult: Result<URL, Error>? = {
                guard destination == "file", !failed, let output, FileManager.default.fileExists(atPath: output.path)
                else { return nil }
                return Result {
                    let folder = try MediaDestination.screenshot.directory()
                    return try MediaDestination.publishScreenshot(output, in: folder)
                }
            }()
            DispatchQueue.main.async {
                defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
                guard let self else { return }
                self.capture = nil
                self.captureScratch = nil
                if failed || (output.map { !FileManager.default.fileExists(atPath: $0.path) } == true) {
                    if mode == "pointed-window" {
                        self.showMessage("窗口截图未完成", "确认该窗口仍打开，并检查 kintool 的屏幕录制权限。")
                    } else if mode != "window" {
                        self.showMessage("截图未完成", "请检查「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」。")
                    }
                    return
                }
                if let output, temporary != nil {
                    if let fileResult {
                        if case let .failure(error) = fileResult {
                            self.showMessage("未能保存截图", error.localizedDescription + "\n图片将在标注窗口打开，可另存为 PNG。")
                            self.openImage(output, action: .annotate, title: "截图 · 尚未保存")
                        }
                    } else if destination == "clipboard" {
                        do {
                            let data = try Data(contentsOf: output)
                            let item = NSPasteboardItem()
                            item.setData(data, forType: .png)
                            let board = NSPasteboard.general
                            board.clearContents()
                            guard board.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
                        } catch {
                            self.showMessage("无法把截图复制到剪贴板", error.localizedDescription)
                            return
                        }
                    } else {
                        let action: CaptureImageAction = destination == "annotate" ? .annotate : (destination == "pin" ? .pin : .ocr)
                        self.openImage(output, action: action, title: "区域截图")
                    }
                }
                if remember, let region, let data = try? PropertyListEncoder().encode(region) {
                    UserDefaults.standard.set(data, forKey: "lastScreenshotRegion")
                }
            }
        }
        capture = process
        captureScratch = temporary
        do {
            try process.run()
        } catch {
            capture = nil
            captureScratch = nil
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            showMessage("无法打开系统截图", error.localizedDescription)
        }
    }

    @objc func screenshotOCR() { startScreenshot(mode: "region", destination: "ocr") }
    @objc func screenshotPin() { startScreenshot(mode: "region", destination: "pin") }
    @objc func clipboardOCR() { useClipboardImage(action: .ocr) }
    @objc func clipboardPin() { useClipboardImage(action: .pin) }
    @objc func screenshotAnnotate() { startScreenshot(mode: "region", destination: "annotate") }
    @objc func clipboardAnnotate() { useClipboardImage(action: .annotate) }
    @objc func chooseImageForAnnotation() { chooseImage(action: .annotate, prompt: "打开图片") }
    @objc func togglePinnedImages() { pins.toggle() }

    @objc func showPinLibrary() {
        do { try pins.library() } catch { showMessage("无法打开贴图库", error.localizedDescription) }
    }

    @objc func chooseImageForOCR() { chooseImage(action: .ocr, prompt: "识别文字") }

    private func chooseImage(action: CaptureImageAction, prompt: String) {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.prompt = prompt
        NSApp.activate(ignoringOtherApps: true)
        if open.runModal() == .OK, let url = open.url { openImage(url, action: action, title: url.lastPathComponent) }
    }

    private func openImage(_ url: URL, action: CaptureImageAction, title: String) {
        do {
            try useImage(ScreenshotImage.read(CGImageSourceCreateWithURL(url as CFURL, nil)), action: action, title: title)
        } catch {
            showMessage("无法处理图片", error.localizedDescription)
        }
    }

    private func useClipboardImage(action: CaptureImageAction) {
        let board = NSPasteboard.general
        for type in [NSPasteboard.PasteboardType.png, .tiff, .init("public.jpeg"), .init("public.heic")] {
            if let data = board.data(forType: type),
               let image = try? ScreenshotImage.read(CGImageSourceCreateWithData(data as CFData, nil)) {
                do { try useImage(image, action: action, title: "剪贴板图片") }
                catch { showMessage("无法保存贴图", error.localizedDescription) }
                return
            }
        }
        showMessage("剪贴板没有可读取的图片", "请先复制图片，或从截图菜单选取区域。")
    }

    private func useImage(_ image: CGImage, action: CaptureImageAction, title: String) throws {
        switch action {
        case .pin:
            try pins.saveAndShow(image)
            return
        case .annotate:
            openScreenshotEditor(image, title: title)
            return
        case .ocr:
            break
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ScreenshotImage.recognize(image) }
            DispatchQueue.main.async {
                switch result {
                case .success(let text): self.showRecognizedText(text)
                case .failure(let error): self.showMessage("无法识别图片文字", error.localizedDescription)
                }
            }
        }
    }

    private func openScreenshotEditor(_ image: CGImage, title: String) {
        let id = UUID()
        let editor = ScreenshotEditor(image: image, title: title)
        editor.closed = { [weak self] in self?.screenshotEditors.removeValue(forKey: id) }
        screenshotEditors[id] = editor
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showRecognizedText(_ text: String) {
        guard !text.isEmpty else { showMessage("未识别到文字", "可选取更清晰的图片后重试。"); return }
        let alert = NSAlert()
        alert.messageText = "文字识别结果"
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 510, height: 260)
        let content = scroll.documentView as? NSTextView
        content?.isEditable = false
        content?.font = .systemFont(ofSize: 14)
        content?.string = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "复制文字")
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

}
