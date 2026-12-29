import AppKit
import Carbon
import UniformTypeIdentifiers

final class ClipboardArchiveTools: NSObject {
    private let historyFile = ClipboardHistory.dataDirectory.appendingPathComponent("Clipboard.plist")
    private let recordingKey = "ClipboardHistory.recordingEnabled"
    private var model = ClipboardHistory()
    private lazy var persistence = ClipboardPersistence(file: historyFile)
    private var policy = ClipboardRecordingPolicy()
    private let excludedKey = "ClipboardHistory.excludedApplications"
    private let imagesKey = "ClipboardHistory.includeImages"
    private(set) var excludedApps: [String: String] = [:]
    private(set) var includeImages = true
    var entryCount: Int { model.entries.count }
    var ordinaryCount: Int { model.ordinaryCount }
    var historyBytes: Int { model.entries.reduce(0) { $0 + $1.byteCount } }
    var recordingMessage: String? { historyError }
    private var historyError: String?
    private var historyUnreadable = false
    private var isCollecting = false
    private var timer: Timer?
    private var lastChange = 0
    private var isPaused = false
    private(set) var isCompressing = false
    private var historyPanel: ClipboardPanel?
    private lazy var plainTextBoard = PlainTextPasteboard(.general)
    private var clipboardRestore: DispatchWorkItem?

    @MainActor @objc func openHistoryPanel() {
        guard NSApp.modalWindow == nil else { return }
        if historyPanel == nil {
            historyPanel = ClipboardPanel { [weak self] id, action, target in
                guard let self, let entry = self.model.entry(id) else { return }
                if action == .pin {
                    self.togglePin(id)
                } else if action == .remove {
                    self.deleteHistoryItem(id)
                } else if action == .plainText {
                    self.usePlainText(from: entry, target: target)
                } else if let target, CGPreflightPostEventAccess() {
                    self.paste(entry, into: target, fromStack: false, copyIfFocusChanged: true)
                } else {
                    self.copy(entry)
                }
            }
        }
        if recording { pollClipboard() }
        historyPanel?.present(model.displayEntries, target: pasteTarget)
    }

    deinit {
        timer?.invalidate()
    }

    func restoreHistory() {
        excludedApps = UserDefaults.standard.dictionary(forKey: excludedKey) as? [String: String] ?? [:]
        policy.excludedIDs = Set(excludedApps.keys)
        includeImages = UserDefaults.standard.object(forKey: imagesKey) as? Bool ?? true
        do {
            model = try ClipboardHistory.load(from: historyFile)
            if UserDefaults.standard.bool(forKey: recordingKey) { startRecording() }
        } catch {
            historyUnreadable = true
            historyError = "无法读取历史，请清空历史后重试。"
        }
    }

    func populate(_ menu: NSMenu) {
        let history = NSMenu(title: "剪贴板历史")
        history.autoenablesItems = false
        history.delegate = self
        add(history.title, nil, to: menu).submenu = history
    }

    fileprivate func buildHistory(_ history: NSMenu) {
        history.removeAllItems()
        if recording { pollClipboard() }
        add("打开剪贴板历史…", #selector(openHistoryPanel), to: history)
        let enable = add("记录剪贴板历史并保存到本机", #selector(toggleHistory), to: history)
        enable.state = timer == nil ? .off : .on
        enable.isEnabled = !historyUnreadable
        add(isPaused ? "继续记录" : "暂停本次记录", #selector(togglePause), to: history)
            .isEnabled = timer != nil
        add("清理普通记录…", #selector(clearOrdinary), to: history).isEnabled = ordinaryCount > 0
        add("清空全部历史、分组与队列…", #selector(clearHistory), to: history)
            .isEnabled = !model.entries.isEmpty || historyError != nil
        if let historyError {
            add(historyError, nil, to: history).isEnabled = false
        }

        let stack = NSMenu(title: "粘贴队列（\(model.stack.count)）")
        stack.autoenablesItems = false
        add(stack.title, nil, to: history).submenu = stack
        add("粘贴队首", #selector(pasteStack), to: stack).isEnabled = !model.stack.isEmpty
        let collect = add("本次运行自动将新记录加入队列", #selector(toggleCollection), to: stack)
        collect.state = isCollecting ? .on : .off
        collect.isEnabled = timer != nil
        add("清空队列", #selector(clearStack), to: stack).isEnabled = !model.stack.isEmpty
        for (index, id) in model.stack.enumerated() {
            if let entry = model.entry(id) {
                add("\(index + 1). \(entry.title)", nil, to: stack).isEnabled = false
            }
        }

        let pinned = model.entries.filter(\.isPinned)
        if !pinned.isEmpty {
            history.addItem(.separator())
            for entry in pinned { addEntry(entry, to: history) }
            history.addItem(.separator())
        }
        let groups = Dictionary(grouping: model.entries.compactMap { entry in
            entry.group.map { (name: $0, entry: entry) }
        }, by: \.name)
        for group in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let section = NSMenu(title: group)
            section.autoenablesItems = false
            add("分组 · " + group, nil, to: history).submenu = section
            for item in groups[group] ?? [] { addEntry(item.entry, to: section) }
        }
        let recent = model.entries.filter { $0.group == nil && !$0.isPinned }
        if !recent.isEmpty {
            history.addItem(.separator())
            for entry in recent { addEntry(entry, to: history) }
        }
    }

    private var pasteTarget: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    func pasteClipboardAsPlainText() {
        guard NSApp.modalWindow == nil, let target = pasteTarget else { return }
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            NSSound.beep()
            return
        }
        guard let value = plainTextBoard.readText() else { NSSound.beep(); return }
        pastePlainText(value.text, to: target, ifUnchanged: value.change)
    }

    private func usePlainText(from entry: ClipboardHistory.Entry, target: NSRunningApplication?) {
        guard let text = entry.plainTextForPaste else { NSSound.beep(); return }
        guard let target, CGPreflightPostEventAccess() else {
            finishPlainTextPaste()
            let board = NSPasteboard.general
            board.clearContents()
            if !board.setString(text, forType: .string) { NSSound.beep() }
            lastChange = board.changeCount
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.pastePlainText(text, to: target, ifUnchanged: NSPasteboard.general.changeCount)
        }
    }

    private func pastePlainText(_ text: String, to target: NSRunningApplication, ifUnchanged change: Int) {
        let pid = target.processIdentifier
        guard pasteTarget?.processIdentifier == pid else { NSSound.beep(); return }
        if recording { pollClipboard() }
        guard sendPaste(to: pid, afterWriting: { plainTextBoard.putTemporaryText(text, ifUnchanged: change) }) else {
            NSSound.beep()
            return
        }
        lastChange = NSPasteboard.general.changeCount
        clipboardRestore?.cancel()
        let restore = DispatchWorkItem { [weak self] in self?.finishPlainTextPaste() }
        clipboardRestore = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: restore)
    }

    func finishPlainTextPaste() {
        guard let restore = clipboardRestore else { return }
        restore.cancel()
        clipboardRestore = nil
        if plainTextBoard.restore() { lastChange = NSPasteboard.general.changeCount }
    }

    private func addEntry(_ entry: ClipboardHistory.Entry, to history: NSMenu) {
        let actions = NSMenu(title: entry.title)
        actions.autoenablesItems = false
        let row = add((entry.isPinned ? "置顶 · " : "") + entry.title, nil, to: history)
        row.submenu = actions
        row.image = entry.image

        let options: [(String, Selector, Bool)] = [
            ("复制", #selector(copyEntry(_:)), true),
            ("粘贴到当前应用", #selector(pasteEntry(_:)), true),
            ("加入粘贴队列", #selector(enqueue(_:)), model.stack.count < ClipboardHistory.maxStack),
            (entry.isPinned ? "取消置顶" : "置顶", #selector(pinEntry(_:)), true),
            ("编辑分组…", #selector(editGroup(_:)), true),
            ("移除此项", #selector(removeEntry(_:)), true),
        ]
        for (title, action, enabled) in options {
            let item = add(title, action, to: actions)
            item.representedObject = entry.id
            item.isEnabled = enabled
        }
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        timer?.invalidate()
        timer = nil
        isPaused = false
        isCollecting = false
        persistence.flush()
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func startRecording() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        _ = policy.activated(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        lastChange = NSPasteboard.general.changeCount
        let poller = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            self?.pollClipboard()
        }
        poller.tolerance = 0.1
        timer = poller
        RunLoop.main.add(poller, forMode: .common)
    }

    @objc private func activated(_ notification: Notification) {
        guard !policy.excludedIDs.isEmpty else { return }
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if policy.activated(app?.bundleIdentifier) {
            lastChange = NSPasteboard.general.changeCount
        }
    }

    func setIncludeImages(_ enabled: Bool) {
        includeImages = enabled
        UserDefaults.standard.set(enabled, forKey: imagesKey)
        if recording { lastChange = NSPasteboard.general.changeCount }
    }

    func setExcludedApp(_ identifier: String, name: String?) {
        guard !identifier.isEmpty else { return }
        excludedApps[identifier] = name
        UserDefaults.standard.set(excludedApps, forKey: excludedKey)
        policy.excludedIDs = Set(excludedApps.keys)
        _ = policy.activated(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if recording { lastChange = NSPasteboard.general.changeCount }
    }

    var recording: Bool { timer != nil }
    var recordingPaused: Bool { isPaused }
    var canRecord: Bool { !historyUnreadable }

    @objc private func toggleHistory() { setRecording(!recording) }

    func setRecording(_ enabled: Bool) {
        guard enabled != recording else { return }
        if enabled {
            guard canRecord else { return }
            guard save(model) else { return }
            startRecording()
        } else {
            stop()
        }
        UserDefaults.standard.set(timer != nil, forKey: recordingKey)
    }

    @objc private func togglePause() { setPaused(!isPaused) }

    func setPaused(_ paused: Bool) {
        guard recording, paused != isPaused else { return }
        lastChange = NSPasteboard.general.changeCount
        isPaused = paused
        timer?.fireDate = paused ? .distantFuture : Date().addingTimeInterval(0.75)
    }

    @objc func clearOrdinary() {
        guard model.ordinaryCount > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "清理普通剪贴板记录？"
        alert.informativeText = "保留置顶、已分组和队列中的记录。不会更改系统剪贴板。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清理")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var updated = model
        updated.removeOrdinary()
        if save(updated) { lastChange = NSPasteboard.general.changeCount }
    }

    @objc func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空 kintool 已保存的剪贴板历史？"
        alert.informativeText = "同时清除置顶记录、分组与粘贴队列。此操作无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn, save(ClipboardHistory()) else { return }
        lastChange = NSPasteboard.general.changeCount
    }

    private func apply(_ updated: ClipboardHistory) {
        model = updated
        MainActor.assumeIsolated {
            if historyPanel?.window?.isVisible == true { historyPanel?.update(updated.displayEntries) }
        }
        historyError = nil
        historyUnreadable = false
    }

    private func recordFailure() {
        historyError = "无法保存历史，记录已停止。请检查可用空间和文件权限。"
        stop()
        UserDefaults.standard.set(false, forKey: recordingKey)
    }

    @discardableResult
    private func save(_ updated: ClipboardHistory) -> Bool {
        do {
            try persistence.saveNow(updated)
            apply(updated)
            return true
        } catch {
            recordFailure()
            return false
        }
    }

    private func pollClipboard() {
        guard recording, !isPaused else { return }
        let board = NSPasteboard.general
        let change = board.changeCount
        guard change != lastChange else { return }
        lastChange = change
        guard !policy.lastExcluded,
              !policy.isExcluded(NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
              let entry = ClipboardHistory.Entry(board: board, includeImages: includeImages,
                                                 excludedApps: policy.excludedIDs) else { return }
        var updated = model
        if updated.record(entry, collecting: isCollecting) {
            apply(updated)
            persistence.stage(updated) { [weak self] in self?.recordFailure() }
        } else if model.entries.first?.representations != entry.representations {
            historyError = "历史空间不足。请移除部分记录，或取消置顶、分组或入队。"
        }
    }

    private func selectedEntry(_ sender: NSMenuItem) -> ClipboardHistory.Entry? {
        guard let id = sender.representedObject as? UUID else { return nil }
        return model.entry(id)
    }

    @objc private func copyEntry(_ sender: NSMenuItem) {
        if let entry = selectedEntry(sender) { _ = copy(entry) }
    }

    @discardableResult
    private func copy(_ entry: ClipboardHistory.Entry) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        let wrote = board.writeObjects([entry.pasteboardItem()])
        lastChange = board.changeCount
        if !wrote { showResult("未能写入剪贴板", style: .warning) }
        return wrote
    }

    @objc private func pasteEntry(_ sender: NSMenuItem) {
        if let entry = selectedEntry(sender) { paste(entry, fromStack: false) }
    }

    @objc private func pasteStack() {
        if let id = model.stack.first, let entry = model.entry(id) { paste(entry, fromStack: true) }
    }

    private func paste(_ entry: ClipboardHistory.Entry, fromStack: Bool) {
        guard let app = pasteTarget else {
            showResult("请先把光标放在目标应用的输入位置，再从菜单栏选择粘贴。", style: .warning)
            return
        }
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            showResult("允许 kintool 使用辅助功能后，请回到目标应用并重新选择粘贴。", style: .warning)
            return
        }
        paste(entry, into: app, fromStack: fromStack)
    }

    private func paste(_ entry: ClipboardHistory.Entry, into app: NSRunningApplication,
                       fromStack: Bool, copyIfFocusChanged: Bool = false) {
        let pid = app.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            guard self.pasteTarget?.processIdentifier == pid else {
                if copyIfFocusChanged { self.copy(entry) }
                return
            }
            guard !fromStack || self.model.stack.first == entry.id,
                  self.sendPaste(to: pid, afterWriting: { self.copy(entry) }) else { return }
            if fromStack {
                var updated = self.model
                updated.stack.removeFirst()
                self.save(updated)
            }
        }
    }

    private func sendPaste(to pid: pid_t, afterWriting write: () -> Bool) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              write() else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    @objc private func enqueue(_ sender: NSMenuItem) {
        guard let entry = selectedEntry(sender), model.stack.count < ClipboardHistory.maxStack else { return }
        var updated = model
        updated.stack.append(entry.id)
        save(updated)
    }

    @objc private func toggleCollection() {
        isCollecting.toggle()
    }

    @objc private func clearStack() {
        var updated = model
        updated.stack.removeAll()
        save(updated)
    }

    @objc private func editGroup(_ sender: NSMenuItem) {
        guard let entry = selectedEntry(sender) else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = entry.group ?? ""
        let alert = NSAlert()
        alert.messageText = "编辑剪贴板分组"
        alert.informativeText = "输入分组名称，留空会移回最近记录。"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        var updated = model
        updated.setGroup(name.isEmpty ? nil : name, for: entry.id)
        save(updated)
    }

    @objc private func pinEntry(_ sender: NSMenuItem) {
        if let entry = selectedEntry(sender) { togglePin(entry.id) }
    }

    private func togglePin(_ id: UUID) {
        var updated = model
        updated.togglePin(id)
        save(updated)
    }

    @objc private func removeEntry(_ sender: NSMenuItem) {
        if let entry = selectedEntry(sender) { deleteHistoryItem(entry.id) }
    }

    private func deleteHistoryItem(_ id: UUID) {
        var updated = model
        updated.remove(id)
        save(updated)
    }

    @MainActor func chooseDestination(for sources: [URL], format: String, encrypt: Bool = false) {
        guard !isCompressing, let first = sources.first else { return }
        isCompressing = true
        NSApp.activate(ignoringOtherApps: true)
        let save = NSSavePanel()
        save.allowedContentTypes = [UTType(filenameExtension: format) ?? .archive]
        save.allowsOtherFileTypes = false
        save.canCreateDirectories = true
        save.directoryURL = first.deletingLastPathComponent()
        save.message = sources.count == 1 ? "压缩 " + first.lastPathComponent : "压缩所选的 \(sources.count) 个项目"
        save.nameFieldStringValue = (sources.count == 1 ? sources[0].lastPathComponent : "归档") + "." + format
        let field = encrypt ? ZIPPasswordField(placeholder: "加密密码") : nil
        let confirmation = encrypt ? ZIPPasswordField(placeholder: "再次输入密码") : nil
        if let field, let confirmation {
            let fields = NSStackView(views: [field, confirmation])
            fields.orientation = .vertical
            fields.spacing = 6
            for entry in [field, confirmation] {
                entry.widthAnchor.constraint(equalToConstant: 310).isActive = true
            }
            fields.frame = NSRect(x: 0, y: 0, width: 310, height: 56)
            save.accessoryView = fields
        }
        guard save.runModal() == .OK, let destination = save.url else {
            isCompressing = false
            return
        }

        let password = field?.stringValue
        let passwordsMatch = password == confirmation?.stringValue
        field?.stringValue = ""
        confirmation?.stringValue = ""
        if let password {
            guard passwordsMatch else {
                isCompressing = false
                showResult("两次输入的密码不同", style: .warning)
                return
            }
            do { try EncryptedZIP.validatePassword(password) } catch {
                isCompressing = false
                showResult("无法创建加密归档", detail: error.localizedDescription, style: .warning)
                return
            }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.createArchive(from: sources, at: destination, format: format, password: password) }
            }.value
            isCompressing = false
            switch result {
            case .success:
                showResult("归档已创建", detail: destination.path)
            case .failure(let error):
                showResult("无法创建归档", detail: error.localizedDescription, style: .warning)
            }
        }
    }

    func confirmQuickArchive(_ sources: [URL], format: String, separate: Bool) {
        guard !isCompressing, !sources.isEmpty else { return }
        let stamp = Self.archiveDateStamp()
        guard let plan = Self.quickArchivePlan(sources, format: format, separate: separate, date: stamp) else {
            showResult("所选文件位于不同目录", detail: "使用「压缩为 \(format.uppercased())…」可选择统一的保存位置。",
                       style: .warning)
            return
        }

        confirmArchivePlan(plan, format: format, title: separate ? "逐项压缩为 \(format.uppercased())" : "就地压缩为 \(format.uppercased())")
    }

    func configureBatchArchive(_ sources: [URL]) {
        guard !isCompressing, !sources.isEmpty else { return }
        let format = NSSegmentedControl(labels: ["ZIP", "7z"], trackingMode: .selectOne, target: nil, action: nil)
        format.selectedSegment = 0
        format.setAccessibilityLabel("归档格式")
        let layout = NSSegmentedControl(labels: ["逐项压缩", "合并为一个归档"],
                                        trackingMode: .selectOne, target: nil, action: nil)
        layout.selectedSegment = 0
        layout.setAccessibilityLabel("打包方式")
        let destination = NSSegmentedControl(labels: ["保存在原目录", "选择保存文件夹…"],
                                             trackingMode: .selectOne, target: nil, action: nil)
        destination.selectedSegment = 0
        destination.setAccessibilityLabel("保存位置")
        let date = NSButton(checkboxWithTitle: "归档名称加上日期", target: nil, action: nil)
        date.state = .on
        let options = NSStackView(views: [format, layout, destination, date])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 9
        options.frame.size = options.fittingSize
        let alert = NSAlert()
        alert.messageText = "批量压缩 \(sources.count) 个项目"
        alert.accessoryView = options
        alert.addButton(withTitle: "预览")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let archiveFormat = format.selectedSegment == 0 ? "zip" : "7z"
        let separate = layout.selectedSegment == 0
        let sameParent = sources.allSatisfy {
            $0.deletingLastPathComponent().standardizedFileURL == sources[0].deletingLastPathComponent().standardizedFileURL
        }
        var folder: URL?
        if destination.selectedSegment == 1 || (!separate && !sameParent) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = sources[0].deletingLastPathComponent()
            panel.prompt = "选为保存位置"
            panel.message = "选择所有归档的保存位置。"
            guard panel.runModal() == .OK, let selected = panel.url else { return }
            folder = selected
        }

        do {
            let plan = try Self.batchArchivePlan(sources, format: archiveFormat, separate: separate,
                                                 date: date.state == .on ? Self.archiveDateStamp() : nil, folder: folder)
            confirmArchivePlan(plan, format: archiveFormat, title: separate ? "确认逐项压缩" : "确认合并压缩")
        } catch {
            showResult("无法安排批量压缩", detail: error.localizedDescription, style: .warning)
        }
    }

    private static func archiveDateStamp() -> String {
        Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash))
    }

    private func confirmArchivePlan(_ plan: [QuickArchiveJob], format: String, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "将创建 \(plan.count) 个 \(format.uppercased()) 归档，保留源文件和已有的同名归档。"
        let list = NSTextView.scrollableTextView()
        list.frame = NSRect(x: 0, y: 0, width: 500, height: 140)
        if let text = list.documentView as? NSTextView {
            text.isEditable = false
            text.string = plan.map(\.destination.path).joined(separator: "\n")
        }
        alert.accessoryView = list
        alert.addButton(withTitle: "压缩")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isCompressing = true

        DispatchQueue.global(qos: .userInitiated).async {
            let failures = plan.compactMap { job -> String? in
                do {
                    try Self.createArchive(from: job.sources, at: job.destination, format: format)
                    return nil
                } catch {
                    return job.destination.path + " · " + error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                self.isCompressing = false
                let destinations = Array(Set(plan.map { $0.destination.deletingLastPathComponent().path })).sorted()
                let lines = failures.isEmpty ? destinations : failures
                let remaining = lines.count - min(lines.count, 8)
                let detail = (Array(lines.prefix(8)) + (remaining > 0 ? ["另有 \(remaining) 项"] : [])).joined(separator: "\n")
                self.showResult("完成 \(plan.count - failures.count) / \(plan.count) 个归档", detail: detail,
                                style: failures.isEmpty ? .informational : .warning)
            }
        }
    }

    struct QuickArchiveJob {
        let sources: [URL]
        let destination: URL
    }

    static func quickArchivePlan(
        _ sources: [URL], format: String, separate: Bool, date: String
    ) -> [QuickArchiveJob]? {
        guard let first = sources.first else { return nil }
        func job(for urls: [URL], near source: URL, name: String) -> QuickArchiveJob {
            let output = source.deletingLastPathComponent().appendingPathComponent("\(name) \(date).\(format)")
            return QuickArchiveJob(sources: urls, destination: output)
        }
        if separate { return sources.map { job(for: [$0], near: $0, name: $0.lastPathComponent) } }
        let folder = first.deletingLastPathComponent().standardizedFileURL
        guard sources.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder }) else { return nil }
        return [job(for: sources, near: first, name: sources.count == 1 ? first.lastPathComponent : "归档")]
    }

    static func batchArchivePlan(_ sources: [URL], format: String, separate: Bool, date: String?,
                                 folder: URL?) throws -> [QuickArchiveJob] {
        guard let first = sources.first else { return [] }
        let dateSuffix = date.map { " " + $0 } ?? ""
        func job(_ contents: [URL], named name: String) -> QuickArchiveJob {
            let parent = folder ?? contents[0].deletingLastPathComponent()
            let output = parent.appendingPathComponent(name + dateSuffix).appendingPathExtension(format)
            return QuickArchiveJob(sources: contents, destination: output)
        }

        let plan = separate ? sources.map { job([$0], named: $0.lastPathComponent) }
            : [job(sources, named: sources.count == 1 ? first.lastPathComponent : "归档")]
        let paths = plan.map { normalizedArchivePath($0.destination) }
        guard Set(paths).count == paths.count else { throw ArchiveError.duplicateDestinations }
        let sourceFolders = try sources.compactMap { source -> [String]? in
            guard try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return nil }
            return URL(fileURLWithPath: normalizedArchivePath(source)).pathComponents
        }
        let folders = plan.map { URL(fileURLWithPath: normalizedArchivePath($0.destination.deletingLastPathComponent())).pathComponents }
        guard !folders.contains(where: { folder in sourceFolders.contains { folder.starts(with: $0) } }) else {
            throw ArchiveError.outputInsideSource
        }
        return plan
    }

    private static func normalizedArchivePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private enum ArchiveError: LocalizedError {
        case duplicateDestinations
        case duplicateNames
        case outputInsideSource
        case unsupportedSource(String)
        case zipFailed(Int32)
        case publishFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .duplicateDestinations:
                return "多个归档将使用相同的输出路径。请选择分别保存到原目录，或分批处理。"
            case .duplicateNames:
                return "所选项目中有同名项目。请分开压缩。"
            case .outputInsideSource:
                return "请将归档保存到所选文件夹之外。"
            case .unsupportedSource(let path):
                return "无法归档此项目：\(path)"
            case .zipFailed(let status):
                return "系统压缩失败（退出状态 \(status)）。"
            case .publishFailed(let code):
                return code == EEXIST ? "目标已存在。请选择其他文件名。"
                    : "无法保存归档：\(String(cString: strerror(code)))"
            }
        }
    }

    static func createArchive(from sources: [URL], at destination: URL, format: String, password: String? = nil) throws {
        let files = FileManager.default
        let locale = Locale(identifier: "en_US_POSIX")
        let names = sources.map {
            $0.lastPathComponent.folding(options: .caseInsensitive, locale: locale)
                .precomposedStringWithCanonicalMapping
        }
        guard Set(names).count == names.count else { throw ArchiveError.duplicateNames }

        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let target = parent.appendingPathComponent(destination.lastPathComponent)
        for source in sources {
            let type = try source.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
            try validateArchiveEntry(source, type: type)
            if type == .directory {
                // Compare inode IDs so aliases in spelling on case-insensitive volumes match.
                let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
                let sourceID = try source.resourceValues(forKeys: key).fileResourceIdentifier
                var ancestor = parent
                while true {
                    let ancestorID = try ancestor.resourceValues(forKeys: key).fileResourceIdentifier
                    if let sourceID, let ancestorID, sourceID.isEqual(ancestorID) {
                        throw ArchiveError.outputInsideSource
                    }
                    if ancestor.path == "/" { break }
                    let next = ancestor.deletingLastPathComponent().standardizedFileURL
                    if next.path.isEmpty || next.path == ancestor.path { break }
                    ancestor = next
                }
                var walkError: Error?
                guard let entries = files.enumerator(at: source, includingPropertiesForKeys: [.fileResourceTypeKey],
                                                     errorHandler: { _, error in walkError = error; return false }) else {
                    throw ArchiveError.unsupportedSource(source.path)
                }
                for case let entry as URL in entries {
                    let entryType = try entry.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
                    try validateArchiveEntry(entry, type: entryType)
                }
                if let walkError { throw walkError }
            }
        }

        let staging = parent.appendingPathComponent(".mactoolkit-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("archive." + format)
        if let password {
            guard format == "zip" else { throw EncryptedZIP.Failure.operation }
            try EncryptedZIP.create(from: sources, at: archive, password: password)
        } else if format == "7z" {
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["--format", "7zip", "-cf", archive.path] + sources.flatMap {
                ["-C", $0.deletingLastPathComponent().path, "./" + $0.lastPathComponent]
            }
            tar.standardInput = FileHandle.nullDevice
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationReason == .exit, tar.terminationStatus == 0 else {
                throw ArchiveError.zipFailed(tar.terminationStatus)
            }
        } else {
            for source in sources {
                let zip = Process()
                zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                zip.currentDirectoryURL = source.deletingLastPathComponent()
                zip.arguments = ["-q", "-r", "-y", "-MM", "-nw",
                                 archive.path, "./" + source.lastPathComponent]
                var environment = ProcessInfo.processInfo.environment
                environment.removeValue(forKey: "ZIPOPT")
                environment.removeValue(forKey: "ZIP")
                zip.environment = environment
                zip.standardInput = FileHandle.nullDevice
                try zip.run()
                zip.waitUntilExit()
                guard zip.terminationReason == .exit, zip.terminationStatus == 0 else {
                    throw ArchiveError.zipFailed(zip.terminationStatus)
                }
            }

        }

        // Publish atomically on the same volume, failing even for a dangling destination symlink.
        guard renamex_np(archive.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ArchiveError.publishFailed(errno)
        }
    }

    private static func validateArchiveEntry(_ url: URL, type: URLFileResourceType?) throws {
        guard !url.lastPathComponent.isEmpty, url.lastPathComponent != "/",
              type == .regular || type == .directory || type == .symbolicLink else {
            throw ArchiveError.unsupportedSource(url.path)
        }
    }

    private func showResult(_ title: String, detail: String = "", style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = style
        alert.runModal()
    }
}


extension ClipboardArchiveTools: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { buildHistory(menu) }
}
