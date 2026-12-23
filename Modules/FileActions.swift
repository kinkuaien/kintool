import AppKit
import ImageIO
import UniformTypeIdentifiers
import Darwin

enum FileActions {
    static func containingFolder(for url: URL) throws -> URL {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { return url }
        return url.deletingLastPathComponent()
    }

    static func createTextFile(in folder: URL) throws -> URL {
        for number in 1...999 {
            let name = number == 1 ? "新建文本.txt" : "新建文本 \(number).txt"
            let file = folder.appendingPathComponent(name)
            do {
                try Data().write(to: file, options: .withoutOverwriting)
                return file
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}


extension FileActions {
    enum Template: String, CaseIterable {
        case markdown, json, csv

        var title: String {
            switch self {
            case .markdown: "Markdown"
            case .json: "JSON"
            case .csv: "CSV"
            }
        }

        var contents: Data {
            switch self {
            case .markdown: Data("# 标题\n".utf8)
            case .json: Data("{}\n".utf8)
            case .csv: Data("".utf8)
            }
        }
    }

    enum Operation {
        case copy, move, rename, convert(ImageFormat)
    }

    struct Transfer {
        let source: URL
        let destination: URL
    }

    enum ActionError: LocalizedError {
        case invalidName, noChanges, duplicate, descendants, invalidImage
        case notOrdinaryFile(String)
        case fileOperation(Int32)

        var errorDescription: String? {
            switch self {
            case .invalidName: "文件名不能为空，且不能包含 / 或 :。"
            case .noChanges: "这组设置没有改变任何文件名。"
            case .duplicate: "多个所选项目有相同的目标名称。请分批操作。"
            case .descendants: "目标在源文件夹内，或所选项目包含互相嵌套的文件夹与文件。"
            case .invalidImage: "无法读取或转换这张图片。"
            case .notOrdinaryFile(let path): "请选择普通文件。无法整理：\(path)"
            case .fileOperation(let code):
                switch code {
                case EEXIST: "同名目标已存在，已保留原有项目。"
                default: String(cString: strerror(code))
                }
            }
        }
    }

    static func validateName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != ".", name != "..",
              !name.unicodeScalars.contains(where: {
                  $0 == "/" || $0 == ":" || CharacterSet.controlCharacters.contains($0)
              }) else { throw ActionError.invalidName }
    }

    static func renamePlan(for sources: [URL], prefix: String, suffix: String) throws -> [Transfer] {
        guard !prefix.isEmpty || !suffix.isEmpty else { throw ActionError.noChanges }
        return try sources.map { source in
            let isFolder = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let ext = isFolder ? "" : source.pathExtension
            let stem = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
            let name = prefix + stem + suffix + (ext.isEmpty ? "" : "." + ext)
            try validateName(name)
            return Transfer(source: source, destination: source.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    struct FolderGroup {
        let folder: URL
        var transfers: [Transfer]
    }

    static func groupByFileName(_ sources: [URL]) throws -> [FolderGroup] {
        var groups: [FolderGroup] = []
        var groupIndexes: [String: Int] = [:]
        var seen = Set<URL>()
        for original in sources {
            let file = original.standardizedFileURL
            guard seen.insert(file).inserted else { continue }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw ActionError.notOrdinaryFile(file.path)
            }
            let parent = file.deletingLastPathComponent().resolvingSymlinksInPath()
            let stem = file.deletingPathExtension().lastPathComponent
            let name = stem == file.lastPathComponent ? stem + " 文件夹" : stem
            try validateName(name)
            let candidate = parent.appendingPathComponent(name, isDirectory: true)
            let key = candidate.path.precomposedStringWithCanonicalMapping.lowercased()
            let index: Int
            if let existing = groupIndexes[key] {
                index = existing
            } else {
                index = groups.count
                groupIndexes[key] = index
                groups.append(FolderGroup(folder: candidate, transfers: []))
            }
            let folder = groups[index].folder
            groups[index].transfers.append(Transfer(source: file, destination: folder.appendingPathComponent(file.lastPathComponent)))
        }
        try validatePlan(groups.flatMap(\.transfers), for: .move)
        return groups
    }

    static func moveIntoNamedFolder(_ group: FolderGroup) -> [String] {
        // Creating the folder exclusively avoids merging into a pre-existing directory.
        guard mkdir(group.folder.path, 0o777) == 0 else {
            let error = ActionError.fileOperation(errno)
            return group.transfers.map { "\($0.source.path)\n\(error.localizedDescription)" }
        }
        let failures = group.transfers.compactMap { transfer -> String? in
            do {
                try perform(.move, on: transfer)
                return nil
            } catch {
                return "\(transfer.source.path)\n\(error.localizedDescription)"
            }
        }
        if failures.count == group.transfers.count { _ = rmdir(group.folder.path) }
        return failures
    }

    static func validatePlan(_ plan: [Transfer], for operation: Operation) throws {
        let destinations = plan.map {
            $0.destination.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent($0.destination.lastPathComponent).path
                .precomposedStringWithCanonicalMapping.lowercased()
        }
        guard Set(destinations).count == plan.count else { throw ActionError.duplicate }

        switch operation {
        case .move, .rename:
            let directories = try plan.compactMap { item -> stat? in
                let source = try statInfo(item.source)
                return (source.st_mode & S_IFMT) == S_IFDIR ? source : nil
            }
            for item in plan {
                if try ancestorExists(of: item.source.deletingLastPathComponent(), among: directories) {
                    throw ActionError.descendants
                }
            }
        case .copy, .convert:
            break
        }
    }

    private static func ancestorExists(of folder: URL, among directories: [stat]) throws -> Bool {
        guard !directories.isEmpty else { return false }
        var current = folder.resolvingSymlinksInPath().standardizedFileURL
        while true {
            let identity = try statInfo(current)
            if directories.contains(where: { $0.st_dev == identity.st_dev && $0.st_ino == identity.st_ino }) {
                return true
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return false }
            current = parent
        }
    }

    static func perform(_ operation: Operation, on item: Transfer) throws {
        let folder = item.destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let destination = folder.appendingPathComponent(item.destination.lastPathComponent)
        let source = try statInfo(item.source)
        if source.st_mode & S_IFMT == S_IFDIR, try ancestorExists(of: folder, among: [source]) {
            throw ActionError.descendants
        }
        switch operation {
        case .rename:
            try publish(item.source, to: destination)
        case .move:
            do {
                try publish(item.source, to: destination)
            } catch ActionError.fileOperation(let code) where code == EXDEV || code == ENOTSUP {
                try FileManager.default.moveItem(at: item.source, to: destination)
            }
        case .copy, .convert:
            var existing = stat()
            if lstat(destination.path, &existing) == 0 { throw ActionError.fileOperation(EEXIST) }
            guard errno == ENOENT else { throw ActionError.fileOperation(errno) }
            let staging = folder.appendingPathComponent(".kintool-file-\(UUID().uuidString)", isDirectory: true)
            let manager = FileManager.default
            try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: staging) }
            let payload = staging.appendingPathComponent(destination.lastPathComponent)
            if case .convert(let format) = operation {
                try format.convert(item.source, to: payload)
            } else {
                try manager.copyItem(at: item.source, to: payload)
            }
            try publish(payload, to: destination)
        }
    }

    private static func statInfo(_ file: URL) throws -> stat {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw ActionError.fileOperation(errno) }
        return info
    }

    private static func publish(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ActionError.fileOperation(errno)
        }
    }
}

extension FileActions {
    enum ImageFormat: String, CaseIterable {
        case png, jpeg

        var type: UTType { self == .png ? .png : .jpeg }
        var fileExtension: String { self == .png ? "png" : "jpg" }

        func convert(_ source: URL, to destination: URL) throws {
            guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
                  CGImageSourceGetCount(input) > 0,
                  let output = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil)
            else { throw ActionError.invalidImage }

            let options: [CFString: Any] = self == .jpeg ? [
                kCGImageDestinationLossyCompressionQuality: 0.92,
                kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1),
            ] : [:]
            CGImageDestinationAddImageFromSource(output, input, 0, options as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw ActionError.invalidImage }
        }
    }
}
