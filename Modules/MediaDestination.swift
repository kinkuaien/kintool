import Foundation

enum MediaDestination: String, CaseIterable, Identifiable {
    case screenshot, video, audio
    var id: Self { self }

    var title: String {
        switch self {
        case .screenshot: "截图 PNG"
        case .video: "录屏 MP4"
        case .audio: "录音 M4A"
        }
    }

    var defaultDirectory: URL {
        switch self {
        case .screenshot: URL.desktopDirectory
        case .video: ClipboardHistory.dataDirectory.appendingPathComponent("Screen Recordings", isDirectory: true)
        case .audio: ClipboardHistory.dataDirectory.appendingPathComponent("Recordings", isDirectory: true)
        }
    }

    private var key: String { "MediaDestination." + rawValue }

    func customFolder(in defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: key), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func choose(_ folder: URL?, in defaults: UserDefaults = .standard) throws {
        guard let folder else { defaults.removeObject(forKey: key); return }
        guard folder.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try check(folder)
        defaults.set(folder.standardizedFileURL.path, forKey: key)
    }

    /// Never recreate a missing user folder (especially an unmounted external volume).
    func directory(in defaults: UserDefaults = .standard) throws -> URL {
        let custom = customFolder(in: defaults)
        let folder = custom ?? defaultDirectory
        if custom == nil && self != .screenshot {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try check(folder)
        return folder
    }

    private func check(_ directory: URL) throws {
        var isFolder: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path, isDirectory: &isFolder), isFolder.boolValue,
              fm.isWritableFile(atPath: directory.path) else {
            throw Unavailable(name: title, path: directory.path)
        }
    }

    private struct Unavailable: LocalizedError {
        let name: String
        let path: String
        var errorDescription: String? {
            "\(name) 文件夹不可用或无法写入。请重新连接磁盘，或在「截图与贴图 → 保存位置」更换文件夹。\n\(path)"
        }
    }

    static func publishScreenshot(_ source: URL, in folder: URL, at time: Date = Date()) throws -> URL {
        let stamp = time.formatted(Date.ISO8601FormatStyle(timeZone: .current)
            .year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "T", with: " ")
        for number in 1...999 {
            let suffix = number == 1 ? "" : " \(number)"
            let output = folder.appendingPathComponent("截图 \(stamp)\(suffix).png", isDirectory: false)
            do {
                // The exclusive copy also handles an external disk on a different volume.
                try FileManager.default.copyItem(at: source, to: output)
                return output
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

enum ScreenshotAction: String, CaseIterable, Identifiable {
    case clipboard, file, annotate, pin, ocr

    var id: Self { self }
    var title: String {
        switch self {
        case .clipboard: "复制到剪贴板"
        case .file: "保存 PNG"
        case .annotate: "打开标注"
        case .pin: "贴到屏幕"
        case .ocr: "识别文字"
        }
    }

    static var shortcut: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "Screenshot.shortcutAction") ?? "") ?? .clipboard
    }
}

enum VideoPreferences {
    static let frameRates = [15, 24, 30, 60]
    static var frameRate: Int {
        let preferred = UserDefaults.standard.integer(forKey: "Video.frameRate")
        return frameRates.contains(preferred) ? preferred : 30
    }
    static var showsCursor: Bool { UserDefaults.standard.object(forKey: "Video.cursor") as? Bool ?? true }
    static var shortcutAudio: Bool { UserDefaults.standard.bool(forKey: "Video.shortcutAudio") }
}
