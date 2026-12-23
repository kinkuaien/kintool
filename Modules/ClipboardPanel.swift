import AppKit

@MainActor
final class ClipboardPanel: NSWindowController, NSWindowDelegate, NSTextFieldDelegate,
                            NSTableViewDataSource, NSTableViewDelegate {
    enum Action { case copy, paste, plainText }

    private let search = NSTextField()
    private let table = ClipboardResultsTable()
    private let message = NSTextField(labelWithString: "")
    private let pasteButton = NSButton(title: "粘贴", target: nil, action: nil)
    private let plainTextButton = NSButton(title: "粘贴为纯文本", target: nil, action: nil)
    private let copyButton = NSButton(title: "复制", target: nil, action: nil)
    private var entries: [ClipboardHistory.Entry] = []
    private var matches: [ClipboardHistory.Entry] = []
    private var target: NSRunningApplication?
    private let useEntry: (UUID, Action, NSRunningApplication?) -> Void

    init(useEntry: @escaping (UUID, Action, NSRunningApplication?) -> Void) {
        self.useEntry = useEntry
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 360),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "剪贴板历史"
        panel.minSize = NSSize(width: 380, height: 250)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()

        search.placeholderString = "搜索内容或分组"
        search.setAccessibilityLabel("搜索剪贴板历史")
        search.delegate = self
        search.controlSize = .large
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        table.addTableColumn(column)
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
        let content = NSStackView(views: [search, scroll, footer])
        content.orientation = .vertical
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        panel.contentView = content
        for view in [search, scroll, footer] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func present(_ entries: [ClipboardHistory.Entry], target: NSRunningApplication?) {
        if window?.isVisible != true {
            self.target = target
            search.stringValue = ""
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
        returnFocus(to: previous)
    }

    private func filter() {
        let selected = entry(at: table.selectedRow)?.id
        let query = search.currentEditor()?.string ?? search.stringValue
        matches = entries.filter { $0.matches(query) }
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
        let detail = NSTextField(labelWithString: entry.group.map { "分组 · " + $0 } ?? entry.kind)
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
        copyButton.isEnabled = selection != nil
        pasteButton.isEnabled = copyButton.isEnabled && canPaste
        plainTextButton.title = canPaste ? "粘贴为纯文本" : "复制纯文本"
        plainTextButton.isEnabled = selection?.canPasteAsPlainText == true
    }

    @objc private func pasteSelection() { commit(.paste) }
    @objc private func copySelection() { commit(.copy) }
    @objc private func usePlainText() { commit(.plainText) }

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
