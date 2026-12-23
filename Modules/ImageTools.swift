import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ScreenshotImage {
    static func read(_ source: CGImageSource?) throws -> CGImage {
        guard let source,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= 24_000_000 / height,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height),
              ] as CFDictionary) else { throw ImageError.invalidImage }
        return image
    }

    static func recognize(_ image: CGImage) throws -> String {
        #if arch(x86_64)
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0, translated == 1 {
            return try recognizeNatively(image)
        }
        #endif
        return try recognizeWithVision(image)
    }

    static func recognizeWithVision(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let options = ["zh-Hans", "en-US", "zh-Hant"]
        let supported = try request.supportedRecognitionLanguages()
        let languages = options.filter { supported.contains($0) }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    #if arch(x86_64)
    private static func recognizeNatively(_ image: CGImage) throws -> String {
        guard let executable = Bundle.main.executableURL else { throw ImageError.nativeOCRFailed }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("input.png")
        try png(image).write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/arch")
        process.arguments = ["-arm64", executable.path, "--ocr-file", input.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { throw ImageError.nativeOCRFailed }
        return text
    }
    #endif

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ImageError.invalidImage }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw ImageError.invalidImage }
        return data as Data
    }
}

enum ImageError: LocalizedError {
    case invalidImage, storageLimit, nativeOCRFailed

    var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取此图片，或图片超过 2400 万像素。"
        case .storageLimit: "贴图库最多保留 20 张图片或 128 MB。移除旧贴图后可继续添加。"
        case .nativeOCRFailed: "无法运行 Apple 芯片原生的文字识别。"
        }
    }
}

struct PinStore {
    let directory: URL
    private let files = FileManager.default

    func list() throws -> [URL] {
        do {
            return try files.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey, .fileSizeKey])
                .filter { url in
                    url.pathExtension == "png" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
                        && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
                .sorted {
                    let left = try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate
                    let right = try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate
                    return (left ?? .distantPast) > (right ?? .distantPast)
                }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func add(_ png: Data) throws -> URL {
        let saved = try list()
        let used = try saved.reduce(0) { sum, file in
            sum + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        guard saved.count < 20, png.count <= 128 * 1024 * 1024 - used else { throw ImageError.storageLimit }
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        try png.write(to: file, options: .atomic)
        return file
    }

    func remove(_ file: URL) throws {
        guard let stored = try list().first(where: { $0.lastPathComponent == file.lastPathComponent }) else { return }
        try files.trashItem(at: stored, resultingItemURL: nil)
    }
}

@MainActor
final class PinnedImages: NSObject, NSWindowDelegate {
    private let store = PinStore(directory: ClipboardHistory.dataDirectory.appendingPathComponent("Pinned Images"))
    private var panels: [String: NSPanel] = [:]
    private var hidden = false

    func saveAndShow(_ image: CGImage) throws {
        let stored = try store.add(ScreenshotImage.png(image))
        show(image, from: stored)
    }

    func toggle() {
        guard !panels.isEmpty else { return }
        hidden.toggle()
        for panel in panels.values {
            if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        }
    }

    var hasOpenPins: Bool { !panels.isEmpty }
    var areHidden: Bool { hidden }

    func library() throws {
        let files = try store.list()
        let alert = NSAlert()
        alert.messageText = "贴图库"
        guard !files.isEmpty else {
            alert.informativeText = "从截图或剪贴板添加贴图后，可以在这里重新打开。"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }

        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        for (index, file) in files.enumerated() {
            let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            let time = date?.formatted(date: .abbreviated, time: .shortened) ?? ""
            choices.addItem(withTitle: "\(index + 1) · \(time)")
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
               let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 32,
               ] as CFDictionary) {
                choices.lastItem?.image = NSImage(cgImage: thumbnail, size: .zero)
            }
        }
        alert.accessoryView = choices
        alert.addButton(withTitle: "打开贴图")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移到废纸篓").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard files.indices.contains(choices.indexOfSelectedItem) else { return }
        let file = files[choices.indexOfSelectedItem]
        switch response {
        case .alertFirstButtonReturn:
            let image = try ScreenshotImage.read(CGImageSourceCreateWithURL(file as CFURL, nil))
            show(image, from: file)
        case .alertThirdButtonReturn:
            try store.remove(file)
            panels[file.lastPathComponent]?.close()
        default: break
        }
    }

    private func show(_ image: CGImage, from file: URL) {
        let id = file.lastPathComponent
        if let panel = panels[id] {
            if hidden { toggle() }
            panel.orderFrontRegardless()
            return
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
        let scale = min(0.6 * visible.width / CGFloat(image.width), 0.6 * visible.height / CGFloat(image.height), 1)
        let size = NSSize(width: max(1, CGFloat(image.width) * scale), height: max(1, CGFloat(image.height) * scale))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "kintool 贴图"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: image, size: size)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityLabel("固定图片")
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        panel.delegate = self
        panel.center()
        if hidden { toggle() }
        panels[id] = panel
        panel.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let file = panels.first(where: { $0.value === window })?.key else { return }
        panels.removeValue(forKey: file)
        if panels.isEmpty { hidden = false }
    }
}
