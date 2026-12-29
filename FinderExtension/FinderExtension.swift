import FinderSync
import os

@objc(ToolkitFinder)
final class ToolkitFinder: FIFinderSync {
    private let log = Logger(subsystem: "local.kinkuaienkin.mactoolkit.finder", category: "Finder")

    override init() {
        super.init()
        refreshWatchedFolders()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(watchedFoldersDidChange(_:)),
            name: FinderMenuPreferences.watchedFoldersChanged, object: nil, suspensionBehavior: .deliverImmediately)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(watchedFoldersDidChange(_:)),
                                                              name: name, object: nil)
        }
        log.notice("Finder menu provider ready")
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func watchedFoldersDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshWatchedFolders() }
    }

    private func refreshWatchedFolders() {
        let preferences = FinderMenuPreferences.read()
        var urls = preferences.watchedFolderPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // Finder treats other mounted volumes as separate roots.
        if preferences.localVolumes {
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                                 options: .skipHiddenVolumes) ?? []
            urls += volumes.filter {
                $0.path.hasPrefix("/Volumes/") && (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
            }
        }
        urls.append(URL(fileURLWithPath: "/", isDirectory: true))
        if let path = getpwuid(getuid())?.pointee.pw_dir {
            let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            urls.append(home)
            for name in ["Documents", "Desktop", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs"] {
                urls.append(home.appendingPathComponent(name, isDirectory: true))
            }
        }
        let controller = FIFinderSyncController.default()
        controller.directoryURLs = Set(urls)
        log.notice("Updated Finder monitoring roots (\(urls.count, privacy: .public))")
    }

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        let urls = controller.selectedItemURLs() ?? []
        let location = controller.targetedURL()
        if Thread.isMainThread { return buildMenu(kind, urls, location) }
        return DispatchQueue.main.sync { self.buildMenu(kind, urls, location) }
    }

    private func buildMenu(_ kind: FIMenuKind, _ urls: [URL], _ location: URL?) -> NSMenu? {
        let preferences = FinderMenuPreferences.read()
        let menu: NSMenu
        switch kind {
        case .contextualMenuForItems:
            // Finder can provide the selection after building the menu.
            let target = urls.first ?? location
            let files = Self.actionFiles(selection: urls, target: target, inContainer: false)
            menu = Self.makeMenu(target: self, commands: FinderCommand.actions(
                selectionCount: max(1, urls.count), isArchive: target.map(FinderCommand.isArchive) ?? false,
                isFolderBackground: false,
                hasImage: urls.isEmpty ? (target.map(FinderCommand.isImage) ?? false)
                    : urls.contains(where: FinderCommand.isImage),
                isPDF: target.map(FinderCommand.isPDF) ?? false,
                allFiles: (urls.isEmpty ? (target.map { [$0] } ?? []) : urls).allSatisfy { !$0.hasDirectoryPath }
            ).filter(preferences.shows), sizeURLs: files)
        case .contextualMenuForContainer:
            let files = Self.actionFiles(selection: [], target: location, inContainer: true)
            let showSize = preferences.backgroundSize && Self.mayMeasureBackground(location)
            menu = Self.makeMenu(target: self, commands: FinderCommand.actions(
                selectionCount: 0, isArchive: false, isFolderBackground: true).filter {
                    preferences.shows($0) && ($0 != .showSize || showSize)
                },
                folderBackground: true, sizeURLs: files)
        default:
            return nil
        }
        if !menu.items.contains(where: { ($0.representedObject as? String) == FinderCommand.showSize.rawValue }) {
            MenuSizeLine.cancelActive()
        }
        return menu.items.isEmpty ? nil : menu
    }

    static func mayMeasureBackground(_ folder: URL?) -> Bool {
        guard let folder, folder.isFileURL else { return false }
        let path = folder.standardizedFileURL.path
        guard path != "/", path != "/Volumes", path != "/System/Volumes/Data" else { return false }
        return !(path.hasPrefix("/Volumes/") && folder.pathComponents.count == 3)
    }

    static func makeMenu(target: AnyObject, commands: [FinderCommand], folderBackground: Bool = false,
                         sizeURLs: [URL] = []) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if commands.contains(.showSize) {
            // Finder drops an item, and sometimes the whole menu, when action is nil.
            let sizeItem = NSMenuItem(title: "kintool · 大小", action: #selector(ToolkitFinder.acknowledgeSize), keyEquivalent: "")
            sizeItem.representedObject = FinderCommand.showSize.rawValue
            sizeItem.isEnabled = true
            sizeItem.target = target
            menu.addItem(sizeItem)
            MenuSizeLine.attach(sizeItem, urls: sizeURLs)
        }
        let archives = NSMenu(title: "归档")
        let fileTools = NSMenu(title: "文件操作")
        for command in commands {
            if command == .showSize { continue }
            let action: Selector
            var destination = menu
            switch command {
            case .showSize: continue
            case .copy: action = #selector(copyPaths)
            case .copyNames: action = #selector(copyNames)
            case .addToShelf: action = #selector(addToShelf); destination = fileTools
            case .text: action = folderBackground ? #selector(newTextHere) : #selector(newText)
            case .terminal: action = folderBackground ? #selector(openTerminalHere) : #selector(openTerminal)
            case .zip:
                action = #selector(compressZIP)
                destination = archives
            case .encryptedZIP:
                action = #selector(compressEncryptedZIP)
                destination = archives
            case .sevenZip:
                action = #selector(compress7z)
                destination = archives
            case .previewPDF: action = #selector(previewPDF)
            case .extract:
                action = #selector(extractArchive)
                destination = archives
            case .previewArchive:
                action = #selector(previewArchive)
                destination = archives
            case .extractHere:
                action = #selector(extractHere)
                destination = archives
            case .quickZIP:
                action = #selector(quickZIP)
                destination = archives
            case .quick7z:
                action = #selector(quick7z)
                destination = archives
            case .batchArchive:
                action = #selector(batchArchive)
                destination = archives
            case .individualZIP:
                action = #selector(individualZIP)
                destination = archives
            case .template:
                action = folderBackground ? #selector(newTemplateHere) : #selector(newTemplate)
                if !folderBackground { destination = fileTools }
            case .copyTo: action = #selector(copyTo); destination = fileTools
            case .moveTo: action = #selector(moveTo); destination = fileTools
            case .renameBatch: action = #selector(renameBatch); destination = fileTools
            case .groupByFileName: action = #selector(groupByFileName); destination = fileTools
            case .convertImage: action = #selector(convertImage); destination = fileTools
            }
            let title = destination === menu ? "kintool · " + command.title : command.title
            let item = destination.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = command.rawValue
            item.tag = folderBackground ? 1 : 0
        }
        for submenu in [archives, fileTools] where !submenu.items.isEmpty {
            menu.addItem(withTitle: "kintool · " + submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        return menu
    }

    static func copy(_ urls: [URL], to board: NSPasteboard, namesOnly: Bool = false) {
        guard !urls.isEmpty else { return }
        board.clearContents()
        let values = urls.map { namesOnly ? $0.lastPathComponent : $0.path }
        board.setString(values.joined(separator: "\n"), forType: .string)
    }

    @objc func acknowledgeSize() {}

    @objc func copyPaths() { forward(.copy) }
    @objc func copyNames() { forward(.copyNames) }
    @objc func addToShelf() { forward(.addToShelf) }
    @objc func newText() { forward(.text) }
    @objc func newTextHere() { forward(.text, inContainer: true) }
    @objc func openTerminal() { forward(.terminal) }
    @objc func openTerminalHere() { forward(.terminal, inContainer: true) }
    @objc func compressZIP() { forward(.zip) }
    @objc func compressEncryptedZIP() { forward(.encryptedZIP) }
    @objc func compress7z() { forward(.sevenZip) }
    @objc func extractArchive() { forward(.extract) }
    @objc func previewPDF() { forward(.previewPDF) }

    @objc func previewArchive() { forward(.previewArchive) }
    @objc func extractHere() { forward(.extractHere) }
    @objc func quickZIP() { forward(.quickZIP) }
    @objc func quick7z() { forward(.quick7z) }
    @objc func batchArchive() { forward(.batchArchive) }
    @objc func groupByFileName() { forward(.groupByFileName) }
    @objc func individualZIP() { forward(.individualZIP) }
    @objc func newTemplate() { forward(.template) }
    @objc func newTemplateHere() { forward(.template, inContainer: true) }
    @objc func copyTo() { forward(.copyTo) }
    @objc func moveTo() { forward(.moveTo) }
    @objc func renameBatch() { forward(.renameBatch) }
    @objc func convertImage() { forward(.convertImage) }

    static func actionFiles(selection: [URL], target: URL?, inContainer: Bool) -> [URL] {
        if !inContainer, !selection.isEmpty { return selection }
        return target.map { [$0] } ?? []
    }

    private func forward(_ command: FinderCommand, inContainer: Bool = false) {
        guard FinderMenuPreferences.read().shows(command) else { return }
        let controller = FIFinderSyncController.default()
        let files = Self.actionFiles(selection: controller.selectedItemURLs() ?? [],
                                     target: controller.targetedURL(), inContainer: inContainer)
        guard !files.isEmpty else {
            log.notice("No Finder selection for action \(command.rawValue, privacy: .public)")
            return
        }
        if command == .copy || command == .copyNames {
            Self.copy(files, to: .general, namesOnly: command == .copyNames)
            return
        }
        guard let request = FinderRequest(command: command, files: files).url else {
            showError("所选项目过多，或者此操作需要单选。")
            return
        }
        // Resolve the enclosing host so another app cannot claim the request.
        let host = Bundle(for: ToolkitFinder.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        log.notice("Forwarding Finder action \(command.rawValue, privacy: .public)")
        DispatchQueue.main.async {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = command != .addToShelf
            NSWorkspace.shared.open([request], withApplicationAt: host, configuration: configuration) { _, error in
                if let error {
                    self.log.error("Finder handoff failed: \(error.localizedDescription, privacy: .private)")
                    DispatchQueue.main.async { self.showError(error.localizedDescription) }
                }
            }
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "kintool 无法执行 Finder 操作"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private final class MenuSizeLine {
    private static var active: MenuSizeLine?
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func cancelActive() {
        active?.cancel()
        active = nil
    }
    private let urls: [URL]
    private let lock = NSLock()
    private var snapshot = MeasuredSize()
    private var finished = false
    private var cancelled = false
    private weak var item: NSMenuItem?

    private init(urls: [URL]) { self.urls = urls }

    static func attach(_ item: NSMenuItem, urls: [URL]) {
        guard !urls.isEmpty else {
            cancelActive()
            item.title = "kintool · 大小 暂不可用"
            return
        }
        if let current = active, current.urls == urls {
            current.item = item
            current.render()
            return
        }
        let line = MenuSizeLine(urls: urls)
        active?.cancel()
        active = line
        line.item = item
        line.start()
        // Finder may copy the title when this callback returns. Bound all I/O,
        // including file metadata and cache validation, to a short initial wait.
        let completed = line.done.wait(timeout: .now() + .milliseconds(35)) == .success
        line.render()
        if completed { active = nil }
    }

    private let done = DispatchSemaphore(value: 0)

    private func render() {
        lock.lock()
        let value = snapshot
        let complete = finished
        lock.unlock()
        if let item = item {
            Self.apply(value, count: urls.count, finished: complete, to: item)
        }
    }

    private func start() {
        Self.workers.addOperation { [self] in
            var last = Date()
            let measured = FileSizeReport.measureAll(urls, shouldCancel: { self.isCancelled() }) { running in
                self.lock.lock()
                self.snapshot = running
                self.lock.unlock()
                if Date().timeIntervalSince(last) >= 0.2 {
                    last = Date()
                    DispatchQueue.main.async { [weak self] in self?.render() }
                }
            }
            lock.lock()
            snapshot = measured
            finished = !measured.cancelled
            lock.unlock()
            done.signal()
            DispatchQueue.main.async { [self] in
                render()
                if MenuSizeLine.active === self { MenuSizeLine.active = nil }
            }
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private static func apply(_ measured: MeasuredSize, count: Int, finished: Bool, to item: NSMenuItem) {
        item.title = FileSizeReport.menuTitle(measured, count: count, finished: finished)
    }
}
