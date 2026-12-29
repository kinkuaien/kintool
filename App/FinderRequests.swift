import AppKit
import os

extension Toolkit {
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let address = urls.first,
              let request = FinderRequest.decode(address) else { return }
        DispatchQueue.main.async { self.handleFinderRequest(request) }
    }

    private func handleFinderRequest(_ request: FinderRequest) {
        guard NSApp.modalWindow == nil, let file = request.files.first else { return }
        Logger(subsystem: "local.kinkuaienkin.mactoolkit", category: "Finder").notice("Received Finder action \(request.command.rawValue, privacy: .public)")

        guard finderMenuPreferences.shows(request.command) else { return }

        let busy: Bool
        switch request.command {
        case .zip, .encryptedZIP, .sevenZip, .quickZIP, .quick7z, .individualZIP, .batchArchive:
            busy = clipboardArchives.isCompressing
        case .previewArchive, .extract, .extractHere:
            busy = extractor.isExtracting
        case .copyTo, .moveTo, .renameBatch, .groupByFileName, .convertImage:
            busy = isPerformingFinderBatch
        case .addToShelf:
            busy = workflows.shelfFileWorkPending
        default:
            busy = false
        }
        if busy {
            showMessage("上一次操作尚未完成", "这次操作没有开始。请等上一次文件操作结束后重试。")
            return
        }

        // URL handlers accept requests from other local apps. Writes and launching Terminal
        // require user interaction before proceeding.
        switch request.command {
        case .zip:
            clipboardArchives.chooseDestination(for: request.files, format: "zip")
        case .encryptedZIP:
            clipboardArchives.chooseDestination(for: request.files, format: "zip", encrypt: true)
        case .sevenZip:
            clipboardArchives.chooseDestination(for: request.files, format: "7z")
        case .extract:
            extractor.chooseDestination(for: file)
        case .quickZIP, .quick7z, .individualZIP:
            clipboardArchives.confirmQuickArchive(request.files, format: request.command == .quick7z ? "7z" : "zip",
                                                   separate: request.command == .individualZIP)
        case .batchArchive:
            clipboardArchives.configureBatchArchive(request.files)
        case .previewPDF:
            previewPDF(file)
        case .addToShelf:
            workflows.confirmFinderAddition(request.files)
        case .previewArchive:
            extractor.preview(file)
        case .extractHere:
            extractor.extractHere(file)
        case .template:
            createFromTemplate(near: file)
        case .copyTo, .moveTo:
            transferFiles(request.files, move: request.command == .moveTo)
        case .renameBatch:
            renameFiles(request.files)
        case .groupByFileName:
            groupFilesByName(request.files)
        case .convertImage:
            convertImages(request.files)
        case .text, .terminal:
            do {
                let folder = try FileActions.containingFolder(for: file)
                let confirm = NSAlert()
                confirm.messageText = request.command == .text ? "在此处新建纯文本" : "在终端打开此文件夹"
                confirm.informativeText = folder.path
                confirm.addButton(withTitle: "继续")
                confirm.addButton(withTitle: "取消")
                NSApp.activate(ignoringOtherApps: true)
                guard confirm.runModal() == .alertFirstButtonReturn else { return }
                if request.command == .text {
                    try createText(near: folder)
                } else {
                    try openTerminal(near: folder)
                }
            } catch {
                showMessage("无法执行 Finder 操作", error.localizedDescription)
            }
        case .showSize:
            break
        case .copy, .copyNames:
            break
        }
    }
}
