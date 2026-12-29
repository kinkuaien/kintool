import AppKit
import CoreGraphics

final class WorkflowTools: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let gestureEnabledKey = "WorkflowTools.shelfGestureEnabled"
    private static let shelfKey = "WorkflowTools.shelfFiles"
    private static let gestureButtonKey = "WorkflowTools.shelfGestureButton"

    private let defaults = UserDefaults.standard
    private let shelfStorage = ShelfStorage.local
    private var library = ShelfLibrary()
    private lazy var selectedSection = library.sections[0].id
    private var libraryReadable = true
    private var fileWorkInProgress = false
    var shelfFileWorkPending: Bool { fileWorkInProgress }
    private var files: [ShelfEntry] {
        library.sections.first(where: { $0.id == selectedSection })?.entries ?? []
    }
    private var displayedFiles: [ShelfEntry] = []
    private var resolvedFiles: [URL?] = []
    private var visibleRows: [Int] = []
    private var searchText = ""
    private var shelfError: String?
    private var shelf: NSPanel?
    private var table: NSTableView?
    private var shelfHint: NSTextField?
    private var removeButton: NSButton?
    private var addButton: NSButton?
    private var moveButton: NSButton?
    private var exportButton: NSButton?
    private var manageButton: NSButton?
    private var sectionPicker: NSPopUpButton?
    private var storagePicker: NSPopUpButton?
    private static let copyModeKey = "WorkflowTools.shelfSaveCopies"
    var shelfNearDock: Bool {
        get { defaults.bool(forKey: "WorkflowTools.shelfNearDock") }
        set { defaults.set(newValue, forKey: "WorkflowTools.shelfNearDock") }
    }
    private var dropPanels: [ShelfDropPanel] = []
    private var dragPreviewTimer: Timer?

    var shelfDragTrigger: Bool {
        get { defaults.bool(forKey: "WorkflowTools.shelfDragTrigger") }
        set {
            defaults.set(newValue, forKey: "WorkflowTools.shelfDragTrigger")
            startDropTargets()
        }
    }

    func startDropTargets() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if shelfDragTrigger {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshDropTargets),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
        } else if dragPreviewTimer != nil {
            finishDragPreview()
            shelf?.orderOut(nil)
        }
        refreshDropTargets()
    }

    @objc private func refreshDropTargets() {
        dropPanels.forEach { $0.close() }
        dropPanels.removeAll()
        guard shelfDragTrigger else { return }
        dropPanels = NSScreen.screens.map { screen in
            ShelfDropPanel(screen: screen, preview: { [weak self] screen in self?.showDragPreview(on: screen) },
                           accept: { [weak self] files in self?.addFiles(files) ?? false })
        }
        dropPanels.forEach { $0.orderFrontRegardless() }
    }

    private var eventTap: CFMachPort?
    private var eventSource: CFRunLoopSource?

    override init() {
        super.init()
        do {
            library = try shelfStorage.load(legacyData: defaults.data(forKey: Self.shelfKey))
            if let id = defaults.string(forKey: "WorkflowTools.shelfSection").flatMap(UUID.init(uuidString:)),
               library.sections.contains(where: { $0.id == id }) {
                selectedSection = id
            }
        } catch {
            libraryReadable = false
            shelfError = "无法读取暂存列表。请在分区菜单打开存储目录查看文件。"
        }
        installGestureIfEnabled()
    }

    deinit {
        removeGestureTap()
    }

    func populate(_ menu: NSMenu) {
        let open = NSMenuItem(title: "打开文件暂存架", action: #selector(openShelf), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        installGestureIfEnabled()
        let gestures = NSMenu(title: "鼠标侧键手势")
        let enabled = NSMenuItem(title: "启用侧键打开暂存架", action: #selector(toggleGesture), keyEquivalent: "")
        enabled.target = self
        enabled.state = gestureEnabled ? .on : .off
        gestures.addItem(enabled)

        for number in 3...4 {
            let button = NSMenuItem(title: "鼠标按钮 \(number + 1)", action: #selector(selectGestureButton(_:)), keyEquivalent: "")
            button.target = self
            button.tag = number
            button.state = gestureButton == number ? .on : .off
            gestures.addItem(button)
        }

        if gestureEnabled && eventTap == nil {
            gestures.addItem(.separator())
            let retry = NSMenuItem(title: "检查输入监控权限…", action: #selector(requestGestureAccess), keyEquivalent: "")
            retry.target = self
            gestures.addItem(retry)
        }

        let gestureItem = NSMenuItem(title: gestures.title, action: nil, keyEquivalent: "")
        gestureItem.submenu = gestures
        menu.addItem(gestureItem)
    }

    func stop() {
        removeGestureTap()
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        dropPanels.forEach { $0.close() }
        dropPanels.removeAll()
        finishDragPreview()
        shelf?.orderOut(nil)
    }

    var gestureEnabled: Bool {
        defaults.bool(forKey: Self.gestureEnabledKey)
    }

    var gestureButton: Int {
        let number = defaults.integer(forKey: Self.gestureButtonKey)
        return number == 4 ? 4 : 3
    }

    var gestureActive: Bool { eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @objc private func toggleGesture() { setGestureEnabled(!gestureEnabled) }

    func setGestureEnabled(_ enabled: Bool) {
        guard gestureEnabled != enabled else { return }
        defaults.set(enabled, forKey: Self.gestureEnabledKey)
        if enabled {
            requestGestureAccess()
        } else {
            removeGestureTap()
        }
    }

    @objc private func selectGestureButton(_ sender: NSMenuItem) {
        setGestureButton(sender.tag)
    }

    func setGestureButton(_ selection: Int) {
        guard selection == 3 || selection == 4 else { return }
        defaults.set(selection, forKey: Self.gestureButtonKey)
    }

    @objc private func requestGestureAccess() {
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        installGestureIfEnabled()
    }

    private func installGestureIfEnabled() {
        guard gestureEnabled, eventTap == nil, CGPreflightListenEventAccess() else { return }

        let mask = CGEventMask(1) << CGEventType.otherMouseDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                if let context {
                    let owner = Unmanaged<WorkflowTools>.fromOpaque(context).takeUnretainedValue()
                    owner.handleGestureEvent(type, event: event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }

        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }

        eventTap = tap
        eventSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeGestureTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = eventSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        eventSource = nil
    }

    private func handleGestureEvent(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if gestureEnabled, let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        guard type == .otherMouseDown, gestureEnabled,
              event.getIntegerValueField(.mouseEventButtonNumber) == Int64(gestureButton) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.gestureEnabled, self.eventTap != nil else { return }
            self.openShelf()
        }
    }

    func toggleShelf() {
        if let shelf, shelf.isVisible { shelf.orderOut(nil) } else { openShelf() }
    }

    @objc func openShelf() {
        finishDragPreview()
        let panel = prepareShelf()
        if shelfNearDock, !panel.isVisible,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            placeShelfNearDock(panel, on: screen)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func prepareShelf() -> NSPanel {
        let panel = shelf ?? makeShelf()
        shelf = panel
        reloadShelfSections()
        reloadShelf()
        return panel
    }

    private func showDragPreview(on screen: NSScreen) {
        guard shelf?.isVisible != true else { return }
        let panel = prepareShelf()
        placeShelfNearDock(panel, on: screen, leaveRoomForDropTarget: true)
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, NSEvent.pressedMouseButtons == 0 else { return }
            self.finishDragPreview()
            self.shelf?.orderOut(nil)
        }
        timer.tolerance = 0.025
        dragPreviewTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishDragPreview() {
        dragPreviewTimer?.invalidate()
        dragPreviewTimer = nil
    }

    private func placeShelfNearDock(_ panel: NSPanel, on screen: NSScreen, leaveRoomForDropTarget: Bool = false) {
        let visible = screen.visibleFrame
        let margin: CGFloat = 10
        let width = min(panel.frame.width, visible.width)
        let height = min(panel.frame.height, visible.height)
        let edge = ShelfDockEdge.current
        let target = edge.dropTargetFrame(in: visible)
        let x: CGFloat
        let y: CGFloat
        switch edge {
        case .left:
            x = (leaveRoomForDropTarget ? target.maxX : visible.minX) + margin
            y = visible.midY - height / 2
        case .right:
            x = (leaveRoomForDropTarget ? target.minX : visible.maxX) - width - margin
            y = visible.midY - height / 2
        case .bottom:
            x = visible.midX - width / 2
            y = (leaveRoomForDropTarget ? target.maxY : visible.minY) + margin
        }
        panel.setFrame(CGRect(x: max(visible.minX, min(x, visible.maxX - width)),
                              y: max(visible.minY, min(y, visible.maxY - height)),
                              width: width, height: height), display: false)
    }

    private func makeShelf() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 305),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "文件暂存架"
        panel.minSize = NSSize(width: 422, height: 220)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true

        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 26
        table.allowsMultipleSelection = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(revealShelfItem)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setAccessibilityLabel("暂存文件")

        let search = NSSearchField()
        search.placeholderString = "搜索暂存文件"
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchShelf(_:))
        search.translatesAutoresizingMaskIntoConstraints = false

        let add = NSButton(title: "添加…", target: self, action: #selector(addShelfFiles))
        add.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: "")
        hint.lineBreakMode = .byTruncatingTail
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        let remove = NSButton(title: "移除所选", target: self, action: #selector(removeSelected))
        remove.bezelStyle = .rounded
        remove.setContentHuggingPriority(.required, for: .horizontal)
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)
        remove.translatesAutoresizingMaskIntoConstraints = false

        let sections = NSPopUpButton()
        sections.target = self
        sections.action = #selector(pickShelfSection(_:))
        sections.setAccessibilityLabel("暂存架分区")

        let manage = NSButton(title: "分区…", target: self, action: #selector(showSectionMenu(_:)))
        let storage = NSPopUpButton()
        storage.addItems(withTitles: ["文件引用", "保存副本"])
        storage.selectItem(at: defaults.bool(forKey: Self.copyModeKey) ? 1 : 0)
        storage.setAccessibilityLabel("添加方式")
        storage.toolTip = "文件引用保留原文件位置。保存副本会占用本机磁盘空间。"
        storage.target = self
        storage.action = #selector(selectShelfStorage(_:))

        let spacer = NSView()
        let top = NSStackView(views: [sections, manage, spacer, storage])
        top.spacing = 6
        top.translatesAutoresizingMaskIntoConstraints = false
        sections.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        storage.setContentCompressionResistancePriority(.required, for: .horizontal)

        let export = NSButton(title: "存到…", target: self, action: #selector(exportSelected))
        export.toolTip = "将选中的项目复制到文件夹"
        let move = NSButton(title: "移至…", target: self, action: #selector(showMoveMenu(_:)))
        let actions = NSStackView(views: [export, move, remove])
        actions.spacing = 6
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)

        let content = NSView()
        content.addSubview(top)
        content.addSubview(search)
        content.addSubview(add)
        content.addSubview(scroll)
        content.addSubview(hint)
        content.addSubview(actions)
        panel.contentView = content
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            search.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: add.leadingAnchor, constant: -8),
            add.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            add.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -8),
            actions.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            hint.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -8),
            hint.centerYAnchor.constraint(equalTo: actions.centerYAnchor)
        ])

        self.table = table
        shelfHint = hint
        removeButton = remove
        addButton = add
        moveButton = move
        exportButton = export
        manageButton = manage
        sectionPicker = sections
        storagePicker = storage
        updateShelfControls()
        panel.initialFirstResponder = search
        panel.center()
        return panel
    }

    private func reloadShelfSections() {
        sectionPicker?.removeAllItems()
        sectionPicker?.addItems(withTitles: library.sections.map(\.name))
        let index = library.sections.firstIndex(where: { $0.id == selectedSection }) ?? 0
        sectionPicker?.selectItem(at: index)
    }

    @objc private func pickShelfSection(_ sender: NSPopUpButton) {
        guard library.sections.indices.contains(sender.indexOfSelectedItem) else { return }
        selectShelfSection(library.sections[sender.indexOfSelectedItem].id)
    }

    private func selectShelfSection(_ id: UUID) {
        selectedSection = id
        defaults.set(id.uuidString, forKey: "WorkflowTools.shelfSection")
        if libraryReadable { shelfError = nil }
        reloadShelfSections()
        reloadShelf()
    }

    @objc private func selectShelfStorage(_ sender: NSPopUpButton) {
        defaults.set(sender.indexOfSelectedItem == 1, forKey: Self.copyModeKey)
    }

    @objc private func showSectionMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        shelfMenuItem("新建分区…", #selector(createShelfSection), in: menu).isEnabled = canChangeShelf
        shelfMenuItem("重命名当前分区…", #selector(renameShelfSection), in: menu).isEnabled = canChangeShelf
        let remove = shelfMenuItem("移除分区并将项目移到第一个分区", #selector(removeShelfSection), in: menu)
        remove.isEnabled = canChangeShelf && selectedSection != library.sections[0].id
        menu.addItem(.separator())
        shelfMenuItem("在 Finder 中打开暂存架存储目录", #selector(revealShelfStorage), in: menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }

    @discardableResult
    private func shelfMenuItem(_ title: String, _ action: Selector, in menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func createShelfSection() { editShelfSection(create: true) }
    @objc private func renameShelfSection() { editShelfSection(create: false) }

    private func editShelfSection(create: Bool) {
        guard canChangeShelf, let shelf else { return }
        let id = selectedSection
        let current = library.sections.first { $0.id == id }
        let alert = NSAlert()
        alert.messageText = create ? "新建暂存架分区" : "重命名暂存架分区"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.setAccessibilityLabel("分区名称")
        if !create { field.stringValue = current?.name ?? "" }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: shelf) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self, self.canChangeShelf else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 40, !name.contains(where: \.isNewline) else {
                self.reportShelf("请输入 1–40 个字符作为分区名称。")
                return
            }
            guard !self.library.sections.contains(where: { (create || $0.id != id)
                && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                self.reportShelf("已有同名分区。")
                return
            }
            var updated = self.library
            let destination: UUID
            if create {
                destination = updated.addSection(named: name)
            } else {
                updated.renameSection(id, to: name)
                destination = id
            }
            if self.saveShelf(updated) { self.selectShelfSection(destination) }
        }
    }

    @objc private func removeShelfSection() {
        guard canChangeShelf, selectedSection != library.sections[0].id else { return }
        var updated = library
        updated.removeSection(selectedSection)
        if saveShelf(updated) { selectShelfSection(updated.sections[0].id) }
    }

    @objc private func revealShelfStorage() {
        if FileManager.default.fileExists(atPath: shelfStorage.directory.path) {
            NSWorkspace.shared.open(shelfStorage.directory)
        } else {
            reportShelf("添加文件后会创建暂存架存储目录。")
        }
    }

    @objc private func showMoveMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for section in library.sections where section.id != selectedSection {
            shelfMenuItem(section.name, #selector(moveSelected(_:)), in: menu).representedObject = section.id
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }

    @objc private func moveSelected(_ sender: NSMenuItem) {
        guard canChangeShelf, let id = sender.representedObject as? UUID else { return }
        var updated = library
        updated.move(Set(selectedFileIndexes.map { displayedFiles[$0].id }), from: selectedSection, to: id)
        if saveShelf(updated) { selectShelfSection(id) }
    }

    @objc private func searchShelf(_ field: NSSearchField) {
        searchText = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadShelf()
    }

    @objc private func addShelfFiles() {
        guard canChangeShelf, let shelf else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "加入暂存架"
        picker.beginSheetModal(for: shelf) { [weak self] result in
            if result == .OK { _ = self?.addFiles(picker.urls) }
        }
    }

    func confirmFinderAddition(_ urls: [URL]) {
        guard canChangeShelf else {
            showFinderShelfError(shelfError ?? "请等待暂存架处理完成后重试。")
            return
        }
        let previousApp = NSWorkspace.shared.frontmostApplication
        let savesCopies = defaults.bool(forKey: Self.copyModeKey)
        let sections = library.sections
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 28), pullsDown: false)
        picker.setAccessibilityLabel("目标暂存架分区")
        picker.addItems(withTitles: sections.map(\.name))
        picker.selectItem(at: sections.firstIndex(where: { $0.id == selectedSection }) ?? 0)
        let names = urls.prefix(4).map { String($0.lastPathComponent.prefix(80)) }
        let preview = (names + (urls.count > names.count ? ["…"] : [])).joined(separator: "\n")
        let mode = savesCopies ? "保存副本" : "文件引用"
        let alert = NSAlert()
        alert.messageText = "将 \(urls.count) 项加入暂存架"
        alert.informativeText = "添加方式为「\(mode)」。请选择目标分区。\n\n\(preview)"
        alert.accessoryView = picker
        alert.addButton(withTitle: "加入")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if let previousApp, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSApp.isActive, !previousApp.isTerminated {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: previousApp) }
            previousApp.activate()
        }
        let index = picker.indexOfSelectedItem
        guard response == .alertFirstButtonReturn, sections.indices.contains(index) else { return }
        if !addFiles(urls, to: sections[index].id, savesCopies: savesCopies, onFailure: { [weak self] in
            self?.showFinderShelfError($0)
        }) {
            showFinderShelfError(shelfError ?? "目标分区已变更，请重试。")
        }
    }

    private func showFinderShelfError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "暂存架未能加入全部项目"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func exportSelected() {
        guard !fileWorkInProgress, let shelf else { return }
        let sources = selectedFileIndexes.compactMap { resolvedFiles[$0] }
        guard !sources.isEmpty else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "复制到此处"
        picker.beginSheetModal(for: shelf) { [weak self] result in
            guard result == .OK, let self, !self.fileWorkInProgress, let destination = picker.url else { return }
            self.beginShelfWork("正在复制到所选文件夹…")
            DispatchQueue.global(qos: .userInitiated).async {
                var successes = 0
                var failures: [String] = []
                for source in sources {
                    do {
                        try FileActions.perform(.copy, on: .init(source: source,
                            destination: destination.appendingPathComponent(source.lastPathComponent)))
                        successes += 1
                    } catch {
                        failures.append(source.lastPathComponent + " · " + error.localizedDescription)
                    }
                }
                let message = (["已复制 \(successes) 项。"] + failures).joined(separator: "\n")
                DispatchQueue.main.async { self.finishShelfWork(message) }
            }
        }
    }

    @objc private func revealShelfItem() {
        guard let table, visibleRows.indices.contains(table.clickedRow),
              let file = resolvedFiles[visibleRows[table.clickedRow]],
              FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    private func reloadShelf() {
        displayedFiles = files
        resolvedFiles = displayedFiles.map(shelfStorage.url(for:))
        visibleRows = displayedFiles.indices.filter { index in
            searchText.isEmpty || displayName(at: index).localizedStandardContains(searchText)
        }
        table?.deselectAll(nil)
        table?.reloadData()
        updateShelfControls()
    }

    private var canChangeShelf: Bool { libraryReadable && !fileWorkInProgress }

    private var selectedFileIndexes: [Int] {
        table?.selectedRowIndexes.compactMap { visibleRows.indices.contains($0) ? visibleRows[$0] : nil } ?? []
    }

    private func displayName(at index: Int) -> String {
        if case let .savedCopy(name) = displayedFiles[index].location { return name }
        return resolvedFiles[index]?.lastPathComponent ?? "不可用"
    }

    private func updateShelfControls() {
        shelfHint?.stringValue = shelfError ?? (searchText.isEmpty
            ? (displayedFiles.isEmpty ? "将文件拖入分区" : "拖出文件，或用「存到…」复制")
            : "显示 \(visibleRows.count) / \(displayedFiles.count) 项")
        shelfHint?.toolTip = shelfHint?.stringValue
        let selected = selectedFileIndexes
        removeButton?.isEnabled = canChangeShelf && !selected.isEmpty
        moveButton?.isEnabled = canChangeShelf && !selected.isEmpty && library.sections.count > 1
        exportButton?.isEnabled = !fileWorkInProgress && selected.contains { index in
            guard let url = resolvedFiles[index] else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
        addButton?.isEnabled = canChangeShelf
        storagePicker?.isEnabled = canChangeShelf
        manageButton?.isEnabled = !fileWorkInProgress
    }

    private func reportShelf(_ message: String?) {
        shelfError = message
        updateShelfControls()
    }

    private func beginShelfWork(_ message: String) {
        fileWorkInProgress = true
        reportShelf(message)
    }

    private func finishShelfWork(_ message: String) {
        fileWorkInProgress = false
        reportShelf(message)
    }

    @objc private func removeSelected() {
        guard canChangeShelf else { return }
        let selected = selectedFileIndexes.map { displayedFiles[$0] }
        guard !selected.isEmpty else { return }
        let copies = selected.filter(\.isCopy)
        var updated = library
        updated.remove(Set(selected.map(\.id)), from: selectedSection)
        guard saveShelf(updated) else { return }
        reloadShelf()
        guard !copies.isEmpty else { return }
        let storage = shelfStorage
        beginShelfWork("正在将所选副本移到废纸篓…")
        DispatchQueue.global(qos: .userInitiated).async {
            let failures = copies.filter { entry in
                do { try storage.trashCopy(entry); return false }
                catch { return true }
            }.count
            let message = failures == 0 ? "已将所选副本移到废纸篓。"
                : "有 \(failures) 份副本留在存储目录，可从「分区…」打开。"
            DispatchQueue.main.async { self.finishShelfWork(message) }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("fileName")
        let label = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField
            ?? NSTextField(labelWithString: "")
        label.identifier = identifier
        label.lineBreakMode = .byTruncatingMiddle
        let index = visibleRows[row]
        let file = resolvedFiles[index]
        let available = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        label.stringValue = displayName(at: index) + (displayedFiles[index].isCopy ? "  ·  副本" : "")
            + (available ? "" : "（不可用）")
        label.textColor = available ? .labelColor : .secondaryLabelColor
        label.toolTip = file?.path
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateShelfControls()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard visibleRows.indices.contains(row), let file = resolvedFiles[visibleRows[row]],
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file as NSURL
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard canChangeShelf, info.draggingSource as? NSTableView !== tableView,
              info.draggingSourceOperationMask.contains(.copy),
              info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }

        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let incoming = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !incoming.isEmpty else { return false }

        return addFiles(incoming)
    }

    private func addFiles(_ incoming: [URL], to section: UUID? = nil, savesCopies: Bool? = nil,
                          onFailure: ((String) -> Void)? = nil) -> Bool {
        let urls = incoming.filter(\.isFileURL)
        guard canChangeShelf, !urls.isEmpty else { return false }
        let target = section ?? selectedSection
        guard library.sections.contains(where: { $0.id == target }) else { return false }
        if !(savesCopies ?? defaults.bool(forKey: Self.copyModeKey)) {
            var updated = library
            updated.add(urls.map { ShelfEntry(location: .reference(ShelfFile($0))) }, to: target)
            guard saveShelf(updated) else { return false }
            finishDragPreview()
            reloadShelf()
            return true
        }

        finishDragPreview()
        let storage = shelfStorage
        beginShelfWork("正在将文件复制到暂存架…")
        DispatchQueue.global(qos: .userInitiated).async {
            var entries: [ShelfEntry] = []
            var failures: [String] = []
            for url in urls {
                do { entries.append(try storage.makeCopy(of: url)) }
                catch { failures.append(url.lastPathComponent + " · " + error.localizedDescription) }
            }
            let copied = entries
            let errors = failures
            DispatchQueue.main.async {
                var updated = self.library
                updated.add(copied, to: target)
                if !copied.isEmpty && !self.saveShelf(updated) {
                    let message = "无法保存暂存列表。已复制的文件保留在暂存架存储目录。"
                    self.finishShelfWork(message)
                    onFailure?(message)
                    return
                }
                self.reloadShelf()
                let message = (["已保存 \(copied.count) 份副本。"] + errors).joined(separator: "\n")
                self.finishShelfWork(message)
                if !errors.isEmpty { onFailure?(message) }
            }
        }
        return true
    }

    private func saveShelf(_ updated: ShelfLibrary) -> Bool {
        do {
            try shelfStorage.save(updated)
            library = updated
            shelfError = nil
            return true
        } catch {
            reportShelf("无法保存暂存列表。")
            return false
        }
    }
}
