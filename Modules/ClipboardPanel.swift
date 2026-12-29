import AppKit

@MainActor
final class ClipboardPanel: NSWindowController, NSWindowDelegate, NSTextFieldDelegate,
                            NSTableViewDataSource, NSTableViewDelegate {
    enum Action { case copy, paste, plainText, pin, remove }

    private let search = NSTextField()
    private let table = ClipboardResultsTable()
    private let pinButton = NSButton(title: "置顶", target: nil, action: nil)
    private let removeButton = NSButton(title: "移除", target: nil, action: nil)
    private let filterControl = NSSegmentedControl(labels: ["全部", "置顶", "文本", "图片"], trackingMode: .selectOne,
                                                    target: nil, action: nil)
    private let message = NSTextField(labelWithString: "")
    private let pasteButton = NSButton(title: "粘贴", target: nil, action: nil)
    private let plainTextButton = NSButton(title: "粘贴为纯文本", target: nil, action: nil)
    private let copyButton = NSButton(title: "复制", target: nil, action: nil)
    private var entries: [ClipboardHistory.Entry] = []
    private var matches: [ClipboardHistory.Entry] = []
    private var searchWorker: Task<[ClipboardHistory.Entry], Never>?
    private var target: NSRunningApplication?
    private let useEntry: (UUID, Action, NSRunningApplication?) -> Void

    init(useEntry: @escaping (UUID, Action, NSRunningApplication?) -> Void) {
        self.useEntry = useEntry
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 414),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "剪贴板历史"
        panel.minSize = NSSize(width: 470, height: 300)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()

        search.placeholderString = "搜索内容或分组，多个关键词用空格分开"
        search.setAccessibilityLabel("搜索剪贴板历史")
        search.delegate = self
        search.controlSize = .large
        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(switchFilter)
        filterControl.setAccessibilityLabel("筛选剪贴板历史")
        pinButton.target = self
        pinButton.action = #selector(pinSelection)
        pinButton.keyEquivalent = "p"
        pinButton.keyEquivalentModifierMask = [.command, .shift]
        pinButton.toolTip = "置顶或取消置顶 ⇧⌘P"
        removeButton.target = self
        removeButton.action = #selector(removeSelection)
        removeButton.keyEquivalent = "\u{8}"
        removeButton.keyEquivalentModifierMask = .command
        removeButton.toolTip = "从历史与队列移除此条 ⌘⌫"
        let filler = NSView()
        filler.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [filterControl, filler, pinButton, removeButton])
        controls.spacing = 6
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 43
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("剪贴板搜索结果")
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(pasteSelection)
        table.onReturn = { [weak self] in self?.pasteSelection() }
        table.onEscape = { [weak self] in self?.close() }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        scroll.borderType = .lineBorder

        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [pasteButton, plainTextButton, copyButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        pasteButton.action = #selector(pasteSelection)
        plainTextButton.action = #selector(usePlainText)
        copyButton.action = #selector(copySelection)
        let footer = NSStackView(views: [message, copyButton, pasteButton, plainTextButton])
        footer.spacing = 8
        let content = NSStackView(views: [search, controls, scroll, footer])
        content.orientation = .vertical
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        panel.contentView = content
        for view in [search, controls, scroll, footer] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func present(_ entries: [ClipboardHistory.Entry], target: NSRunningApplication?) {
        if window?.isVisible != true {
            self.target = target
            search.stringValue = ""
            filterControl.selectedSegment = 0
        }
        update(entries)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(search)
    }

    func update(_ entries: [ClipboardHistory.Entry]) {
        self.entries = entries
        filter()
    }

    func windowWillClose(_ notification: Notification) {
        let previous = target
        target = nil
        searchWorker?.cancel()
        searchWorker = nil
        entries = []
        matches = []
        search.stringValue = ""
        table.reloadData()
        returnFocus(to: previous)
    }

    @objc private func switchFilter() { filter() }

    private func filter() {
        let selected = entry(at: table.selectedRow)?.id
        searchWorker?.cancel()
        searchWorker = nil
        let query = (search.currentEditor()?.string ?? search.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [ClipboardHistory.Entry]
        switch filterControl.selectedSegment {
        case 1: candidates = entries.filter(\.isPinned)
        case 2: candidates = entries.filter { $0.kind != "图片" }
        case 3: candidates = entries.filter { $0.kind == "图片" }
        default: candidates = entries
        }
        if query.isEmpty || candidates.reduce(0, { $0 + $1.searchBytes }) < 512 * 1024 {
            showResults(query.isEmpty ? candidates : candidates.filter { $0.matches(query) }, selected: selected)
            return
        }

        // While filtering large clips, Return must never paste the previous result.
        matches = []
        table.reloadData()
        updateButtons()
        message.stringValue = "正在搜索…"
        let worker = Task.detached(priority: .userInitiated) { () -> [ClipboardHistory.Entry] in
            do { try await Task.sleep(nanoseconds: 90_000_000) } catch { return [] }
            var results: [ClipboardHistory.Entry] = []
            for item in candidates {
                if Task.isCancelled { return [] }
                if item.matches(query) { results.append(item) }
            }
            return results
        }
        searchWorker = worker
        Task { [weak self] in
            let results = await worker.value
            guard let self, self.searchWorker == worker, !worker.isCancelled else { return }
            self.searchWorker = nil
            self.showResults(results, selected: selected)
        }
    }

    private func showResults(_ results: [ClipboardHistory.Entry], selected: UUID?) {
        matches = results
        table.reloadData()
        if !matches.isEmpty {
            let row = matches.firstIndex { $0.id == selected } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        message.stringValue = matches.isEmpty
            ? (entries.isEmpty ? "暂无历史。可在设置中开启记录。" : "没有匹配的记录")
            : "共 \(matches.count) 项 · ↑↓ 选择 · Return \(canPaste ? "粘贴" : "复制")"
        updateButtons()
    }

    func controlTextDidChange(_ notification: Notification) {
        filter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.moveUp(_:)) {
            let offset = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let next = table.selectedRow + offset
            if matches.indices.contains(next) {
                table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
                table.scrollRowToVisible(next)
            }
        } else if command == #selector(NSResponder.insertNewline(_:)) {
            pasteSelection()
        } else if command == #selector(NSResponder.cancelOperation(_:)) {
            close()
        } else {
            return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = entry(at: row) else { return nil }
        let title = NSTextField(labelWithString: entry.title)
        title.lineBreakMode = .byTruncatingTail
        let category = entry.group.map { "分组 · " + $0 } ?? entry.kind
        let detail = NSTextField(labelWithString: (entry.isPinned ? "置顶 · " : "") + category)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        if let image = entry.image {
            let thumbnail = NSImageView(image: image)
            thumbnail.widthAnchor.constraint(equalToConstant: 28).isActive = true
            labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [thumbnail, labels])
            row.edgeInsets.left = 6
            return row
        }
        labels.edgeInsets.left = 6
        return labels
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    private func entry(at index: Int) -> ClipboardHistory.Entry? {
        matches.indices.contains(index) ? matches[index] : nil
    }

    private var canPaste: Bool { target != nil && CGPreflightPostEventAccess() }

    private func updateButtons() {
        let selection = entry(at: table.selectedRow)
        pinButton.title = selection?.isPinned == true ? "取消置顶" : "置顶"
        pinButton.isEnabled = selection != nil
        removeButton.isEnabled = selection != nil
        copyButton.isEnabled = selection != nil
        pasteButton.isEnabled = copyButton.isEnabled && canPaste
        plainTextButton.title = canPaste ? "粘贴为纯文本" : "复制纯文本"
        plainTextButton.isEnabled = selection?.canPasteAsPlainText == true
    }

    @objc private func pasteSelection() { commit(.paste) }
    @objc private func copySelection() { commit(.copy) }
    @objc private func usePlainText() { commit(.plainText) }

    @objc private func pinSelection() {
        guard let entry = entry(at: table.selectedRow) else { return }
        useEntry(entry.id, .pin, nil)
    }

    @objc private func removeSelection() {
        guard let entry = entry(at: table.selectedRow), let window else { return }
        let alert = NSAlert()
        alert.messageText = "从历史记录移除这一项？"
        alert.informativeText = "同时从粘贴队列中移除。系统剪贴板不会改变。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移除")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.useEntry(entry.id, .remove, nil) }
        }
    }

    private func commit(_ action: Action) {
        guard let entry = entry(at: table.selectedRow) else { return }
        let destination = action != .copy && canPaste ? target : nil
        let previous = target
        target = nil
        close()
        returnFocus(to: previous)
        useEntry(entry.id, action, destination)
    }

    private func returnFocus(to app: NSRunningApplication?) {
        guard let app, NSApp.isActive, !app.isTerminated else { return }
        if #available(macOS 14.0, *) { NSApp.yieldActivation(to: app) }
        app.activate()
    }
}

private final class ClipboardResultsTable: NSTableView {
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}": onReturn?()
        case "\u{1b}": onEscape?()
        default: super.keyDown(with: event)
        }
    }
}
