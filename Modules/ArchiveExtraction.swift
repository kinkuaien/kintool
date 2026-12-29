import AppKit
import Darwin

final class ArchiveExtraction: NSObject {
    private(set) var isExtracting = false

    @MainActor func chooseDestination(for archive: URL) {
        guard !isExtracting else { return }
        NSApp.activate(ignoringOtherApps: true)
        let save = NSSavePanel()
        save.canCreateDirectories = true
        save.prompt = "解压"
        save.message = "为 \(archive.lastPathComponent) 选择新建解压文件夹的位置和名称。"
        save.directoryURL = archive.deletingLastPathComponent()
        save.nameFieldStringValue = Self.folderName(for: archive) + "（解压）"
        let options = extractionOptions(for: archive)
        save.accessoryView = options.view
        guard save.runModal() == .OK, let destination = save.url else { return }
        runExtraction(archive, destination: destination, trashSource: options.trash.state == .on,
                      password: takePassword(options.password))
    }

    @MainActor func extractHere(_ archive: URL) {
        guard !isExtracting else { return }
        do {
            let destination = try Self.siblingDestination(for: archive)
            let alert = NSAlert()
            alert.messageText = "在归档旁边新建文件夹并解压"
            alert.informativeText = "\(archive.path) → \(destination.path)"
            let options = extractionOptions(for: archive)
            alert.accessoryView = options.view
            alert.addButton(withTitle: "解压")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            runExtraction(archive, destination: destination, trashSource: options.trash.state == .on,
                          password: takePassword(options.password))
        } catch {
            showResult("无法确定解压位置", detail: error.localizedDescription, warning: true)
        }
    }

    @MainActor private func extractionOptions(for archive: URL) -> (view: NSView, trash: NSButton, password: ZIPPasswordField?) {
        let trash = NSButton(checkboxWithTitle: "解压成功后将原归档移到废纸篓", target: nil, action: nil)
        trash.sizeToFit()
        guard archive.pathExtension.lowercased() == "zip" else { return (trash, trash, nil) }
        let password = ZIPPasswordField(placeholder: "ZIP 密码（普通 ZIP 留空）")
        let stack = NSStackView(views: [password, trash])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        password.widthAnchor.constraint(equalToConstant: 310).isActive = true
        stack.frame = NSRect(x: 0, y: 0, width: 310, height: 56)
        return (stack, trash, password)
    }

    @MainActor private func takePassword(_ field: ZIPPasswordField?) -> String? {
        guard let field, !field.stringValue.isEmpty else { return nil }
        defer { field.stringValue = "" }
        return field.stringValue
    }

    private func runExtraction(_ archive: URL, destination: URL, trashSource: Bool, password: String?) {
        isExtracting = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try Self.extractAndOptionallyTrash(archive, to: destination, trashSource: trashSource, password: password) }
            DispatchQueue.main.async {
                self.isExtracting = false
                switch result {
                case .success(let trashError?):
                    self.showResult("已解压，原归档未移到废纸篓",
                                    detail: destination.path + "\n\n" + trashError.localizedDescription,
                                    warning: true)
                case .success(nil):
                    self.showResult("归档已解压", detail: destination.path)
                case .failure(let error):
                    self.showResult("无法解压归档", detail: error.localizedDescription, warning: true)
                }
            }
        }
    }

    func preview(_ archive: URL) {
        guard !isExtracting else { return }
        isExtracting = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try Self.listContents(of: archive) }
            DispatchQueue.main.async {
                self.isExtracting = false
                switch result {
                case .success(let contents):
                    let alert = NSAlert()
                    alert.messageText = "归档内容"
                    alert.informativeText = archive.path
                    let scroll = NSTextView.scrollableTextView()
                    scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 300)
                    if let text = scroll.documentView as? NSTextView {
                        text.isEditable = false
                        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                        text.string = contents
                    }
                    alert.accessoryView = scroll
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                case .failure(let error):
                    self.showResult("无法预览归档", detail: error.localizedDescription, warning: true)
                }
            }
        }
    }

    private func showResult(_ title: String, detail: String, warning: Bool = false) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = warning ? .warning : .informational
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func folderName(for archive: URL) -> String {
        let name = archive.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz"] where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return archive.deletingPathExtension().lastPathComponent
    }

    static func siblingDestination(for archive: URL) throws -> URL {
        let folder = archive.deletingLastPathComponent()
        let base = folderName(for: archive)
        let stem = (base.isEmpty || base == "." || base == "..") ? "归档（解压）" : base
        for index in 1...999 {
            let name = index == 1 ? stem : stem + " \(index)"
            let candidate = folder.appendingPathComponent(name, isDirectory: true)
            do {
                _ = try entryInfo(candidate)
            } catch ExtractionError.fileOperation(let code) where code == ENOENT {
                return candidate
            }
        }
        throw ExtractionError.fileOperation(EEXIST)
    }

    static func listContents(of archive: URL) throws -> String {
        let source = archive.resolvingSymlinksInPath()
        try validateSource(source)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-tf", source.path]
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        tar.environment = environment
        tar.standardInput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        tar.standardOutput = pipe
        try tar.run()
        let output = pipe.fileHandleForReading
        defer {
            if tar.isRunning { tar.terminate() }
            try? output.close()
            tar.waitUntilExit()
        }
        let limit = 128 * 1024
        var data = Data()
        while data.count <= limit,
              let chunk = try output.read(upToCount: min(16 * 1024, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
        }
        let truncated = data.count > limit
        if !truncated {
            tar.waitUntilExit()
            guard tar.terminationReason == .exit, tar.terminationStatus == 0 else {
                throw ExtractionError.tarFailed(tar.terminationStatus)
            }
        } else if let end = data[..<limit].lastIndex(of: 10) {
            data = data[..<end]
        } else {
            data = data.prefix(limit)
        }
        var listing = String(decoding: data, as: UTF8.self)
        listing.unicodeScalars.removeAll { $0.value != 10 && CharacterSet.controlCharacters.contains($0) }
        if truncated { listing += "\n…（预览已截断）" }
        return listing.isEmpty ? "归档没有条目。" : listing
    }

    @discardableResult
    static func extractAndOptionallyTrash(
        _ archive: URL, to destination: URL, trashSource: Bool, password: String? = nil,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> Error? {
        let original = archive.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(archive.lastPathComponent)
        let snapshot = trashSource ? try entryInfo(original) : nil
        try extract(archive, to: destination, password: password)
        guard let snapshot else { return nil }
        do {
            let current = try entryInfo(original)
            guard snapshot.st_mode & S_IFMT == S_IFREG,
                  snapshot.st_dev == current.st_dev, snapshot.st_ino == current.st_ino,
                  snapshot.st_size == current.st_size,
                  snapshot.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
                  snapshot.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec,
                  snapshot.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
                  snapshot.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else {
                throw ExtractionError.sourceChanged
            }
            try trash(original)
            return nil
        } catch {
            return error
        }
    }

    private enum ExtractionError: LocalizedError {
        case invalidSource
        case sourceChanged
        case tarFailed(Int32)
        case unsafeEntry(String)
        case fileOperation(Int32)

        var errorDescription: String? {
            switch self {
            case .invalidSource:
                return "请选择非空的普通归档文件。"
            case .sourceChanged:
                return "原归档发生变化或是符号链接，已跳过移到废纸篓。"
            case .tarFailed(let status):
                if status == 0 {
                    return "系统解压工具发出了警告，已取消保存。"
                }
                return "系统解压工具无法完整读取或解压此归档（退出状态 \(status)）。"
            case .unsafeEntry(let name):
                return "归档包含链接、特殊文件或不安全的权限：\(name)"
            case .fileOperation(let code):
                if code == EEXIST { return "目标已存在，请选择其他文件夹名称。" }
                return String(cString: strerror(code))
            }
        }
    }

    static func extract(_ archive: URL, to destination: URL, password: String? = nil) throws {
        let files = FileManager.default
        let source = archive.resolvingSymlinksInPath()
        try validateSource(source)

        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let target = parent.appendingPathComponent(destination.lastPathComponent)
        let staging = parent.appendingPathComponent(".mactoolkit-extract-\(UUID().uuidString)",
                                                    isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let payload = staging.appendingPathComponent("contents", isDirectory: true)
        defer {
            // Archived directories can be read-only or inaccessible after tar exits.
            makeDirectoriesRemovable(payload)
            try? files.removeItem(at: staging)
        }
        try files.createDirectory(at: payload, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])

        if let password {
            try EncryptedZIP.extract(source, into: payload, password: password)
        } else {
            try unpackWithTar(source, into: payload, staging: staging)
        }

        let payloadInfo = try entryInfo(payload)
        guard payloadInfo.st_mode & S_IFMT == S_IFDIR else {
            throw ExtractionError.unsafeEntry(payload.lastPathComponent)
        }
        guard chmod(payload.path, 0o700) == 0 else { throw ExtractionError.fileOperation(errno) }
        try validateContents(payload)
        guard renamex_np(payload.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ExtractionError.fileOperation(errno)
        }
    }

    private static func unpackWithTar(_ source: URL, into payload: URL, staging: URL) throws {
        let diagnostics = staging.appendingPathComponent("diagnostics")
        try Data().write(to: diagnostics)
        let log = try FileHandle(forWritingTo: diagnostics)
        defer { try? log.close() }

        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.currentDirectoryURL = payload
        // Keep bsdtar's path safety checks enabled and ignore archived privileged metadata.
        tar.arguments = [
            "--no-same-owner", "--no-same-permissions", "--no-acls", "--no-xattrs",
            "--no-fflags", "--no-mac-metadata", "--keep-old-files", "-xf", source.path,
        ]
        tar.standardInput = FileHandle.nullDevice
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = log
        try tar.run()
        tar.waitUntilExit()
        let logSize = try log.offset()
        // bsdtar can strip leading slashes and still exit successfully with a warning.
        guard tar.terminationReason == .exit, tar.terminationStatus == 0, logSize == 0 else {
            throw ExtractionError.tarFailed(tar.terminationStatus)
        }
    }

    private static func validateSource(_ source: URL) throws {
        let info = try entryInfo(source)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw ExtractionError.invalidSource }
    }

    private static func entryInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw ExtractionError.fileOperation(errno) }
        return info
    }

    private static func validateContents(_ root: URL) throws {
        var directories = [root]
        while let directory = directories.popLast() {
            for entry in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let info = try entryInfo(entry)
                let kind = info.st_mode & S_IFMT
                let ordinary = kind == S_IFDIR || (kind == S_IFREG && info.st_nlink == 1)
                guard ordinary, info.st_mode & (S_ISUID | S_ISGID | S_ISVTX) == 0 else {
                    throw ExtractionError.unsafeEntry(entry.lastPathComponent)
                }
                if kind == S_IFDIR { directories.append(entry) }
            }
        }
    }

    private static func makeDirectoriesRemovable(_ root: URL) {
        var directories = [root]
        while let directory = directories.popLast() {
            guard let info = try? entryInfo(directory), info.st_mode & S_IFMT == S_IFDIR,
                  chmod(directory.path, 0o700) == 0,
                  let children = try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil
                  ) else { continue }
            directories.append(contentsOf: children)
        }
    }
}
