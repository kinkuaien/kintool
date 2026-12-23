import Foundation

enum FinderCommand: String, CaseIterable, Identifiable {
    case copy, copyNames, text, terminal, zip, encryptedZIP, sevenZip, extract
    case previewArchive, extractHere, template, copyTo, moveTo, renameBatch, convertImage
    case quickZIP, quick7z, individualZIP, batchArchive, groupByFileName, previewPDF
    case addToShelf, showSize

    var id: Self { self }

    static let generalCommands: [Self] = [.showSize, .previewPDF, .copy, .copyNames, .addToShelf, .text, .terminal, .template, .copyTo, .moveTo, .renameBatch, .groupByFileName, .convertImage]
    static let archiveCommands: [Self] = [.zip, .encryptedZIP, .sevenZip, .quickZIP, .quick7z, .individualZIP, .batchArchive, .previewArchive, .extractHere, .extract]

    var requiresSingleFile: Bool {
        switch self {
        case .text, .terminal, .extract, .previewArchive, .extractHere, .template, .previewPDF: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .showSize: "菜单显示大小"
        case .copy: "复制绝对路径"
        case .copyNames: "复制文件名"
        case .text: "新建纯文本…"
        case .terminal: "在终端打开…"
        case .zip: "压缩为 ZIP…"
        case .encryptedZIP: "压缩为加密 ZIP…"
        case .sevenZip: "压缩为 7z…"
        case .extract: "选择解压位置…"
        case .previewArchive: "预览归档内容…"
        case .previewPDF: "预览 PDF"
        case .addToShelf: "加入暂存架…"
        case .extractHere: "解压到所在文件夹…"
        case .template: "用模板新建文件…"
        case .copyTo: "复制到文件夹…"
        case .moveTo: "移动到文件夹…"
        case .renameBatch: "批量改名…"
        case .convertImage: "转换图片格式…"
        case .quickZIP: "就地快速压缩为 ZIP…"
        case .quick7z: "就地快速压缩为 7z…"
        case .individualZIP: "逐项压缩为 ZIP…"
        case .batchArchive: "批量压缩选项…"
        case .groupByFileName: "按文件名建文件夹并移入…"
        }
    }

    static func actions(
        selectionCount: Int, isArchive: Bool, isFolderBackground: Bool, hasImage: Bool = false, isPDF: Bool = false, allFiles: Bool = true
    ) -> [Self] {
        if isFolderBackground { return [.showSize, .text, .template, .terminal] }
        guard selectionCount > 0 else { return [] }
        var commands: [Self] = selectionCount == 1
            ? [.copy, .copyNames, .showSize, .text, .terminal, .template]
            : [.copy, .copyNames, .showSize]
        if selectionCount == 1 && isPDF { commands.insert(.previewPDF, at: 0) }
        commands.append(.addToShelf)
        commands += [.zip, .encryptedZIP, .sevenZip, .copyTo, .moveTo, .renameBatch]
        if allFiles { commands.append(.groupByFileName) }
        if hasImage { commands.append(.convertImage) }
        commands += [.quickZIP, .quick7z]
        if selectionCount > 1 { commands += [.individualZIP, .batchArchive] }
        if selectionCount == 1 && isArchive { commands += [.previewArchive, .extractHere, .extract] }
        return commands
    }

    static func isPDF(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "pdf" && !url.hasDirectoryPath
    }

    static func isImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "avif"]
            .contains(url.pathExtension.lowercased())
    }

    static func isArchive(_ url: URL) -> Bool {
        ["zip", "7z", "rar", "tar", "tgz", "tbz", "tbz2", "txz", "tar.gz", "tar.bz2", "tar.xz"]
            .contains { url.lastPathComponent.lowercased().hasSuffix("." + $0) }
    }
}

struct FinderRequest {
    let command: FinderCommand
    let files: [URL]

    var url: URL? {
        var address = URLComponents()
        address.scheme = "kintool-action"
        address.host = command.rawValue.lowercased()
        address.queryItems = files.map { URLQueryItem(name: "path", value: $0.path) }
        guard let result = address.url, Self.decode(result) != nil else { return nil }
        return result
    }

    static func decode(_ url: URL) -> Self? {
        guard url.absoluteString.utf8.count <= 65_536,
              let address = URLComponents(url: url, resolvingAgainstBaseURL: false),
              address.scheme == "kintool-action", address.path.isEmpty, address.fragment == nil,
              address.user == nil, address.password == nil, address.port == nil,
              let command = FinderCommand.allCases.first(where: {
                  $0 != .copy && $0 != .copyNames && $0.rawValue.lowercased() == address.host
              }),
              let items = address.queryItems, (1...128).contains(items.count) else { return nil }
        let paths = items.compactMap { item -> URL? in
            guard item.name == "path", let path = item.value, path.hasPrefix("/"),
                  !path.utf8.contains(0) else { return nil }
            return URL(fileURLWithPath: path)
        }
        guard paths.count == items.count else { return nil }
        if command.requiresSingleFile, paths.count != 1 { return nil }
        if command == .previewPDF, !paths.allSatisfy(FinderCommand.isPDF) { return nil }
        return Self(command: command, files: paths)
    }
}
