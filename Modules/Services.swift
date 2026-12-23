import AppKit
extension Toolkit {
    @objc(applyFileService:userData:error:)
    func applyFileService(
        _ pasteboard: NSPasteboard, userData: String?,
        error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let userData, let command = FinderCommand(rawValue: userData),
              command == .copy || command == .text || command == .terminal else {
            errorPointer.pointee = "未知的 Finder 服务。"
            return
        }
        guard finderMenuPreferences.shows(command) else {
            errorPointer.pointee = "此命令已关闭。请在 kintool 的「右键扩展管理」中开启。"
            return
        }

        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL] ?? []
        guard let first = urls.first else {
            errorPointer.pointee = "请在 Finder 中选择文件或文件夹。"
            return
        }
        do {
            switch command {
            case .copy:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            case .text:
                try createText(near: first)
            case .terminal:
                try openTerminal(near: first)
            default:
                errorPointer.pointee = "未知的 Finder 服务。"
            }
        } catch {
            errorPointer.pointee = error.localizedDescription as NSString
        }
    }

    func createText(near selection: URL) throws {
        let file = try FileActions.createTextFile(in: FileActions.containingFolder(for: selection))
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    func openTerminal(near selection: URL) throws {
        let folder = try FileActions.containingFolder(for: selection)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { throw CocoaError(.fileNoSuchFile) }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: .init()) { _, error in
            if let error {
                DispatchQueue.main.async { self.showMessage("无法打开终端", error.localizedDescription) }
            }
        }
    }
}
