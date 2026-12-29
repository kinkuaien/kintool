import AppKit
import ApplicationServices
import Carbon

@MainActor
final class Toolkit: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let scroll = ScrollController()
    private(set) var finderMenuPreferences = FinderMenuPreferences.read()

    @discardableResult
    func saveFinderMenuPreferences(_ updated: FinderMenuPreferences) -> Bool {
        guard updated.save() else {
            showMessage("无法保存右键扩展设置", "请稍后再试。")
            return false
        }
        let foldersChanged = finderMenuPreferences.watchedFolderPaths != updated.watchedFolderPaths
            || finderMenuPreferences.localVolumes != updated.localVolumes
        finderMenuPreferences = updated
        if foldersChanged {
            DistributedNotificationCenter.default().postNotificationName(FinderMenuPreferences.watchedFoldersChanged,
                                                                         object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
        }
        return true
    }
    private var status: NSStatusItem!
    private var divider: NSStatusItem!
    private let statusMenu = NSMenu(title: "kintool")
    private let statusContextMenu = NSMenu(title: "kintool")
    let captureRegionPicker = CaptureRegionPicker()
    let scrollingScreenshot = ScrollingScreenshot()
    var windowCaptureDelay: Task<Void, Never>?
    var capture: Process?
    var captureScratch: URL?
    var isPerformingFinderBatch = false
    let shortcuts = ShortcutCenter()
    let shelfShortcut = ShortcutCenter(keyPrefix: "shelfShortcut",
                                       defaultBinding: MenuShortcut(keyCode: UInt32(kVK_ANSI_2),
                                           modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "2"),
                                       signature: 0x4B53686C)
    let pdfShortcut = ShortcutCenter(keyPrefix: "pdfShortcut",
                                     defaultBinding: MenuShortcut(keyCode: UInt32(kVK_ANSI_3),
                                         modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "3"),
                                     signature: 0x4B504446)
    let clipboardShortcut = ShortcutCenter(keyPrefix: "clipboardShortcut",
                                           defaultBinding: MenuShortcut(keyCode: UInt32(kVK_ANSI_7),
                                               modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "7"),
                                           signature: 0x4B434C50)
    let plainTextShortcut = ShortcutCenter(keyPrefix: "plainTextShortcut",
                                           defaultBinding: MenuShortcut(keyCode: UInt32(kVK_ANSI_V),
                                               modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "V"),
                                           signature: 0x4B505458)
    let dimmingShortcut = ShortcutCenter(keyPrefix: "dimmingShortcut",
                                         defaultBinding: MenuShortcut(keyCode: UInt32(kVK_ANSI_8),
                                             modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "8"),
                                         signature: 0x4B44494D)
    let captureShortcuts = Dictionary(uniqueKeysWithValues: CaptureShortcut.allCases.map { ($0, $0.makeCenter()) })
    let keyboardMapping = KeyboardMapping()
    let systemTools = SystemTools()
    let extractor = ArchiveExtraction()
    let pdfPreview = FinderPDFPreview()
    let clipboardArchives = ClipboardArchiveTools()
    let workflows = WorkflowTools()
    let pins = PinnedImages()
    var screenshotEditors: [UUID: ScreenshotEditor] = [:]
    let audio = AudioRecording()
    private var screenRecorder: AnyObject?

    @available(macOS 15.0, *)
    private var video: ScreenRecording {
        if let engine = screenRecorder as? ScreenRecording { return engine }
        let engine = ScreenRecording()
        screenRecorder = engine
        engine.onChange = { [weak self] in self?.updateRecordingIndicator() }
        return engine
    }

    var videoPhase: VideoPhase {
        if captureRegionPicker.purpose == .video { return .selectingRegion }
        if #available(macOS 15.0, *) { return video.phase }
        return .unavailable
    }

    var videoMessage: String? {
        if #available(macOS 15.0, *) { return video.recordedDuration ?? video.message }
        return nil
    }

    func startVideo(systemAudio: Bool, region: Bool = false) {
        guard #available(macOS 15.0, *), videoPhase == .idle, !captureActive, NSApp.modalWindow == nil else { return }
        guard region else {
            video.start(systemAudio: systemAudio)
            return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showMessage("区域录屏需要屏幕录制权限", "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 kintool，再重新开始。")
            return
        }
        captureRegionPicker.show(.video) { [weak self] selection in
            guard let self else { return }
            if let selection { self.video.start(region: selection, systemAudio: systemAudio) }
            self.updateRecordingIndicator()
        }
        updateRecordingIndicator()
    }

    @objc func stopVideo() {
        if captureRegionPicker.purpose == .video { captureRegionPicker.cancel() }
        else if #available(macOS 15.0, *) { video.stop() }
    }

    @objc func revealVideo() {
        if #available(macOS 15.0, *) { video.reveal() }
    }
    var menuOrder: [MenuSection] {
        MenuSection.order(restoring: defaults.stringArray(forKey: "StatusMenu.order") ?? [])
    }

    var hiddenMenuSections: Set<MenuSection> {
        Set((defaults.stringArray(forKey: "StatusMenu.hidden") ?? []).compactMap(MenuSection.init(rawValue:)))
    }

    func setMenuSection(_ section: MenuSection, shown: Bool) {
        var hidden = hiddenMenuSections
        if shown { hidden.remove(section) } else { hidden.insert(section) }
        defaults.set(hidden.map(\.rawValue).sorted(), forKey: "StatusMenu.hidden")
    }

    func moveMenuSection(_ section: MenuSection, by offset: Int) {
        var order = menuOrder
        guard let old = order.firstIndex(of: section), order.indices.contains(old + offset) else { return }
        order.swapAt(old, old + offset)
        defaults.set(order.map(\.rawValue), forKey: "StatusMenu.order")
    }

    func resetMenuSections() {
        defaults.removeObject(forKey: "StatusMenu.order")
        defaults.removeObject(forKey: "StatusMenu.hidden")
    }

    private var collapsed = false
    private var settingsWindow: SettingsController?

    var scrollReversed: Bool { defaults.bool(forKey: "reverseScroll") }
    var scrollSpeed: Int {
        let stored = defaults.integer(forKey: "scrollSpeed")
        return (1...3).contains(stored) ? stored : 1
    }
    var scrollActive: Bool { scroll.isRunning }
    var iconsCollapsed: Bool { collapsed }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["scrollSpeed": 1])
        installApplicationMenu()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        clipboardArchives.restoreHistory()
        workflows.startDropTargets()
        keyboardMapping.start()
        systemTools.startInputRules()

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "Toolkit"
        status.button?.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "kintool")
        updateRecordingIndicator()
        systemTools.power.onChange = { [weak self] in self?.updateRecordingIndicator() }
        audio.onChange = { [weak self] in self?.updateRecordingIndicator() }
        statusMenu.delegate = self
        statusContextMenu.delegate = self
        status.button?.target = self
        status.button?.action = #selector(statusClicked(_:))
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        divider = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        divider.autosaveName = "ToolkitDivider"
        divider.button?.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "收起左侧菜单栏图标")
        divider.button?.toolTip = "按住 ⌘ 拖动分隔线到要隐藏的图标右边，工具箱放在分隔线右边"
        divider.button?.target = self
        divider.button?.action = #selector(toggleIcons)

        shortcuts.restore { [weak self] in
            guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.menu) != true else { return }
            self.showStatusMenu(self.statusMenu)
        }
        shelfShortcut.restore { [weak self] in
            guard let self, self.settingsWindow?.isRecordingShortcut != true else { return }
            self.workflows.toggleShelf()
        }
        clipboardShortcut.restore { [weak self] in
            guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.clipboard) != true else { return }
            self.clipboardArchives.openHistoryPanel()
        }
        plainTextShortcut.restore { [weak self] in
            guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.plainText) != true else { return }
            self.clipboardArchives.pasteClipboardAsPlainText()
        }
        dimmingShortcut.restore { [weak self] in
            guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.dimming) != true,
                  NSApp.modalWindow == nil else { return }
            self.systemTools.toggleDimming()
        }
        pdfShortcut.restore(active: pdfPreviewEnabled) { [weak self] in
            guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.pdf) != true else { return }
            self.openPDFPreview(preferFinderSelection: true)
        }
        for (action, center) in captureShortcuts {
            center.restore(active: !action.requiresVideo || videoPhase != .unavailable) { [weak self] in
                guard let self, self.settingsWindow?.handleCurrentShortcutIfRecording(.capture(action)) != true else { return }
                let destination = ScreenshotAction.shortcut.rawValue
                switch action {
                case .screenshot:
                    self.startScreenshot(mode: "region", destination: destination)
                case .lastRegionScreenshot:
                    self.startScreenshot(mode: "last-region", destination: destination)
                case .fixedRegionScreenshot:
                    self.startScreenshot(mode: "fixed-region", destination: destination)
                case .pointedWindowScreenshot:
                    self.captureWindowUnderCursor(destination: destination)
                case .startVideo:
                    self.startVideo(systemAudio: VideoPreferences.shortcutAudio)
                case .startRegionVideo:
                    self.startVideo(systemAudio: VideoPreferences.shortcutAudio, region: true)
                case .stopVideo:
                    self.stopVideo()
                }
            }
        }
        refreshScroll()
        let event = NSAppleEventManager.shared().currentAppleEvent
        let reason = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        let regularLaunch = event?.eventID == AEEventID(kAEOpenApplication) && reason == nil
        if CommandLine.arguments.contains("--settings") || regularLaunch {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if sender.modalWindow == nil { openSettings() }
        return false
    }

    private var pendingWork: [String] {
        var work: [String] = []
        if clipboardArchives.isCompressing { work.append("压缩文件") }
        if extractor.isExtracting { work.append("读取或解压归档") }
        if isPerformingFinderBatch { work.append("批量处理文件") }
        if workflows.shelfFileWorkPending { work.append("处理暂存架文件") }
        if capture != nil { work.append("截取或保存图片") }
        if scrollingScreenshot.state.active { work.append("拼接长截图") }
        if systemTools.power.shortcutRunning { work.append("设置充电上限") }
        return work
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if videoPhase.hasSession {
            showMessage("录屏尚未结束", "请先停止录屏，等待视频保存后再退出。")
            return .terminateCancel
        }
        let pending = pendingWork
        if !pending.isEmpty {
            showMessage("正在" + pending.joined(separator: "、"), "请先完成或取消当前操作，再退出 kintool。")
            return .terminateCancel
        }
        if videoPhase.isSelecting { stopVideo() }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        audio.finishBeforeQuitting()
        shortcuts.stop()
        shelfShortcut.stop()
        pdfShortcut.stop()
        clipboardShortcut.stop()
        plainTextShortcut.stop()
        dimmingShortcut.stop()
        captureShortcuts.values.forEach { $0.stop() }
        keyboardMapping.stop()
        clipboardArchives.stop()
        clipboardArchives.finishPlainTextPaste()
        workflows.stop()
        systemTools.stop()
        scroll.stop()
        captureRegionPicker.cancel()
        scrollingScreenshot.cancel()
        windowCaptureDelay?.cancel()
        if capture?.isRunning == true { capture?.terminate() }
        if let captureScratch { try? FileManager.default.removeItem(at: captureScratch) }
    }

    private func updateRecordingIndicator() {
        let videoActive = videoPhase.hasSession
        let audioActive = audio.phase.canStop
        let symbol = audio.phase == .recording ? "mic.fill" : "mic.slash"
        let battery = systemTools.power
        let style = battery.menuStyle
        if !videoActive, !audioActive, style != .off, let sample = battery.telemetry, let percent = sample.percent {
            let fill = percent >= 88 ? 100 : (percent >= 63 ? 75 : (percent >= 38 ? 50 : (percent >= 13 ? 25 : 0)))
            let image = sample.charging ? "battery.100percent.bolt" : "battery.\(fill)percent"
            let label = "电量 \(percent)% · " + sample.source
            status.length = style == .icon ? NSStatusItem.squareLength : NSStatusItem.variableLength
            status.button?.image = style == .percent ? nil : NSImage(systemSymbolName: image, accessibilityDescription: label)
            status.button?.imagePosition = style == .icon ? .imageOnly : (style == .percent ? .noImage : .imageLeft)
            switch style {
            case .icon, .off:
                status.button?.title = ""
            case .time:
                status.button?.title = sample.estimatedMinutes.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? "—"
            case .percent, .both:
                status.button?.title = "\(percent)%"
            }
            status.button?.toolTip = label
            status.button?.contentTintColor = battery.colorful ? (percent <= 10 ? .systemRed : (sample.charging ? .systemGreen : .systemBlue)) : nil
            appendSystemStatus(battery)
            return
        }
        status.length = NSStatusItem.squareLength
        status.button?.title = ""
        status.button?.imagePosition = .imageOnly
        let icon = videoActive ? "record.circle" : (audioActive ? symbol : "slider.horizontal.3")
        let title = videoActive ? "kintool · " + videoPhase.title
            : (audioActive ? "kintool · " + audio.phase.title : "kintool")
        status.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        status.button?.toolTip = title
        status.button?.contentTintColor = videoActive || audio.phase == .recording ? .systemRed : nil
        if !videoActive, !audioActive { appendSystemStatus(systemTools.power) }
    }

    private func appendSystemStatus(_ battery: BatteryTools) {
        let summary = battery.menuTelemetry.text(chip: battery.chip, memory: battery.memory)
        if !summary.isEmpty {
            let existing = status.button?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            status.button?.title = existing.isEmpty ? summary : existing + " " + summary
            status.length = NSStatusItem.variableLength
            status.button?.imagePosition = status.button?.image == nil ? .noImage : .imageLeft
        }
        let memoryText = battery.memory.map { "内存 \($0.label) · \($0.percent)% · 压力\($0.pressure)" }
        status.button?.toolTip = [status.button?.toolTip, battery.chip?.detail, battery.thermal.detail, memoryText]
            .compactMap { $0 }.joined(separator: "\n")
        let warnMemory = (battery.menuTelemetry == .both || battery.menuTelemetry == .memory)
            && (battery.memory?.percent ?? 0) >= battery.memoryLimit
        if warnMemory || (battery.menuTelemetry != .off && battery.thermal.state == .critical) {
            status.button?.contentTintColor = .systemRed
        }
    }

    @objc func openScreenshotFolder() {
        do {
            let directory = try MediaDestination.screenshot.directory()
            if !NSWorkspace.shared.open(directory) { throw CocoaError(.fileReadUnknown) }
        } catch { showMessage("无法打开截图文件夹", error.localizedDescription) }
    }

    @objc private func beginSilentVideo() { startVideo(systemAudio: false) }
    @objc private func beginVideoWithAudio() { startVideo(systemAudio: true) }
    @objc private func beginRegionVideo() { startVideo(systemAudio: false, region: true) }
    @objc private func beginRegionVideoWithAudio() { startVideo(systemAudio: true, region: true) }

    @objc private func beginAudioRecording() {
        audio.start()
        if audio.phase == .idle, let message = audio.message {
            showMessage("麦克风录音", message)
        }
    }

    @objc private func pauseAudioRecording() { audio.pauseOrResume() }
    @objc private func stopAudioRecording() { audio.stop() }
    @objc private func revealAudioRecording() { audio.reveal() }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let contextClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        showStatusMenu(contextClick ? statusContextMenu : statusMenu)
    }

    private func showStatusMenu(_ menu: NSMenu) {
        guard let button = status.button else { return }
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        button.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: bottom), in: button)
        button.highlight(false)
    }

    @objc private func revealFavorite(_ sender: NSMenuItem) {
        guard let topic = sender.representedObject as? SettingsTopic else { return }
        if settingsWindow == nil { settingsWindow = SettingsController(toolkit: self) }
        settingsWindow?.reveal(topic)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === statusContextMenu {
            add("显示软件界面", #selector(openSettings), to: menu)
            let favorites = SettingsTopic.favorites(in: defaults.string(forKey: "favoriteSettings")
                                                    ?? SettingsTopic.defaultFavorites)
            if !favorites.isEmpty { menu.addItem(.separator()) }
            for topic in favorites {
                let item = add(topic.title, #selector(revealFavorite(_:)), to: menu)
                item.representedObject = topic
                item.image = NSImage(systemSymbolName: topic.page.icon, accessibilityDescription: nil)
            }
            return
        }
        let sections = Dictionary(uniqueKeysWithValues: MenuSection.allCases.map { ($0, NSMenu()) })

        let screenshots = NSMenu(title: "截图")
        for (title, mode, clipboard) in [
            ("区域 → 剪贴板", "region", true), ("上次选区 → 剪贴板", "last-region", true), ("窗口 → 剪贴板", "window", true),
            ("主屏幕 → 剪贴板", "screen", true), ("区域 → 保存 PNG", "region", false),
            ("窗口 → 保存 PNG", "window", false), ("主屏幕 → 保存 PNG", "screen", false),
            ("固定尺寸 → 剪贴板", "fixed-region", true), ("固定尺寸 → 保存 PNG", "fixed-region", false),
            ("光标下窗口延时 2 秒 → 剪贴板", "pointed-window", true),
            ("光标下窗口延时 2 秒 → 保存 PNG", "pointed-window", false),
            ("主屏幕延时 5 秒 → 保存 PNG", "delay", false)
        ] {
            let item = add(title, #selector(takeScreenshot(_:)), to: screenshots)
            item.representedObject = [mode, clipboard ? "clipboard" : "file"]
            item.isEnabled = !captureActive && !videoPhase.isSelecting && (mode != "last-region" || lastScreenshotRegion != nil)
        }
        add("打开截图文件夹", #selector(openScreenshotFolder), to: screenshots)
        screenshots.addItem(.separator())
        for (title, action) in [
            ("区域截图并标注", #selector(screenshotAnnotate)),
            ("标注剪贴板图片", #selector(clipboardAnnotate)),
            ("打开图片标注…", #selector(chooseImageForAnnotation)),
            ("区域截图并识别文字", #selector(screenshotOCR)),
            ("识别剪贴板图片文字", #selector(clipboardOCR)),
            ("识别图片文件文字…", #selector(chooseImageForOCR)),
            ("区域截图并贴图", #selector(screenshotPin)),
            ("从剪贴板贴图", #selector(clipboardPin)),
        ] {
            add(title, action, to: screenshots).isEnabled = !captureActive && !videoPhase.isSelecting
        }
        if #available(macOS 15.2, *) {
            screenshots.addItem(.separator())
            if scrollingScreenshot.state.active {
                if let message = scrollingScreenshot.state.message {
                    add(message, nil, to: screenshots).isEnabled = false
                }
                add("结束滚动长截图并预览…", #selector(previewScrollingScreenshot), to: screenshots).isEnabled =
                    scrollingScreenshot.state.hasImage && !scrollingScreenshot.state.finishing
                add("取消滚动长截图", #selector(cancelScrollingScreenshot), to: screenshots)
            } else {
                add("滚动长截图…", #selector(beginScrollingScreenshot), to: screenshots).isEnabled =
                    !captureActive && !videoPhase.isSelecting
            }
        }
        screenshots.addItem(.separator())
        add(pins.areHidden ? "显示贴图" : "隐藏贴图", #selector(togglePinnedImages), to: screenshots)
            .isEnabled = pins.hasOpenPins
        add("贴图库…", #selector(showPinLibrary), to: screenshots)
        screenshots.autoenablesItems = false
        add("截图与贴图", nil, to: sections[.screenshots]!).submenu = screenshots

        if videoPhase != .unavailable {
            let videoMenu = NSMenu(title: "屏幕录制")
            videoMenu.autoenablesItems = false
            add(videoPhase.title, nil, to: videoMenu).isEnabled = false
            if let message = videoMessage { add(message, nil, to: videoMenu).isEnabled = false }
            add("开始录屏…", #selector(beginSilentVideo), to: videoMenu).isEnabled = videoPhase == .idle && !captureActive
            add("开始录屏（含系统音频）…", #selector(beginVideoWithAudio), to: videoMenu).isEnabled = videoPhase == .idle && !captureActive
            add("区域录屏…", #selector(beginRegionVideo), to: videoMenu).isEnabled = videoPhase == .idle && !captureActive
            add("区域录屏（含系统音频）…", #selector(beginRegionVideoWithAudio), to: videoMenu).isEnabled = videoPhase == .idle && !captureActive
            if videoPhase.isSelecting {
                add("取消选择", #selector(stopVideo), to: videoMenu)
            } else {
                add("停止并保存", #selector(stopVideo), to: videoMenu).isEnabled = videoPhase == .recording || videoPhase == .starting
            }
            add("在 Finder 中查看录屏", #selector(revealVideo), to: videoMenu)
            add(videoPhase.hasSession ? videoPhase.title : videoMenu.title, nil, to: sections[.video]!).submenu = videoMenu
        }

        let audioMenu = NSMenu(title: "麦克风录音")
        audioMenu.autoenablesItems = false
        add(audio.phase.title, nil, to: audioMenu).isEnabled = false
        if let message = audio.message { add(message, nil, to: audioMenu).isEnabled = false }
        add("开始录音", #selector(beginAudioRecording), to: audioMenu).isEnabled = audio.phase == .idle
        add(audio.phase == .paused ? "继续录音" : "暂停录音", #selector(pauseAudioRecording), to: audioMenu)
            .isEnabled = audio.phase.canStop
        add("停止并保存", #selector(stopAudioRecording), to: audioMenu).isEnabled = audio.phase.canStop
        add("在 Finder 中查看录音", #selector(revealAudioRecording), to: audioMenu)
        add(audio.phase.canStop ? audio.phase.title : "麦克风录音", nil, to: sections[.audio]!).submenu = audioMenu

        let wheels = NSMenu(title: "鼠标滚轮")
        let reverse = add("反转垂直方向", #selector(toggleReverse), to: wheels)
        reverse.state = defaults.bool(forKey: "reverseScroll") ? .on : .off
        for speed in [1, 2, 3] {
            let item = add("速度 ×\(speed)", #selector(setSpeed(_:)), to: wheels)
            item.tag = speed
            item.state = speed == defaults.integer(forKey: "scrollSpeed") ? .on : .off
        }
        wheels.addItem(.separator())
        add("检查滚轮权限", #selector(checkScrollPermission), to: wheels)
        add("鼠标滚轮", nil, to: sections[.mouse]!).submenu = wheels

        add(collapsed ? "展开菜单栏图标" : "收起左侧菜单栏图标", #selector(toggleIcons), to: sections[.menuBar]!)
        add("整条菜单栏自动隐藏设置…", #selector(openMenuBarSettings), to: sections[.menuBar]!)
        let system = NSMenu(title: "系统工具")
        systemTools.populate(system)
        add(system.title, nil, to: sections[.system]!).submenu = system
        workflows.populate(sections[.shelf]!)
        clipboardArchives.populate(sections[.clipboard]!)
        let hidden = hiddenMenuSections
        for section in menuOrder {
            let busy = section == .video && videoPhase != .idle && videoPhase != .unavailable
                || section == .audio && audio.phase.canStop
                || section == .screenshots && scrollingScreenshot.state.active
            guard !hidden.contains(section) || busy, let group = sections[section] else { continue }
            for item in group.items {
                group.removeItem(item)
                menu.addItem(item)
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add("显示软件界面", #selector(openSettings), to: menu)
        add("Finder 右键服务说明…", #selector(showFinderHelp), to: menu)
        menu.addItem(.separator())
        for title in pendingWork { add("正在" + title + "…", nil, to: menu).isEnabled = false }
        add("退出 kintool", #selector(quit), to: menu)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func toggleReverse() {
        setScrollConfiguration(reverse: !scrollReversed, speed: scrollSpeed)
    }

    @objc private func setSpeed(_ item: NSMenuItem) {
        setScrollConfiguration(reverse: scrollReversed, speed: item.tag)
    }

    func setScrollConfiguration(reverse: Bool, speed: Int) {
        guard (1...3).contains(speed) else { return }
        defaults.set(reverse, forKey: "reverseScroll")
        defaults.set(speed, forKey: "scrollSpeed")
        if !refreshScroll() { checkScrollPermission() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !scroll.isRunning { refreshScroll() }
    }

    @discardableResult
    private func refreshScroll() -> Bool {
        if !scrollReversed && scrollSpeed == 1 {
            scroll.stop()
            return true
        }
        scroll.multiplier = Double(scrollSpeed) * (scrollReversed ? -1 : 1)
        return scroll.start()
    }

    func requestAccessibility() {
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions(
                [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            )
        }
        let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        if !NSWorkspace.shared.open(settings) {
            showMessage("请打开辅助功能设置", "打开「系统设置 → 隐私与安全性 → 辅助功能」，选择当前运行的应用：\(Bundle.main.bundleURL.path)")
        }
    }

    @objc func checkScrollPermission() {
        let trusted = AXIsProcessTrusted()
        if trusted {
            let available: Bool
            if scrollReversed || scrollSpeed != 1 {
                available = refreshScroll()
            } else {
                available = scroll.start()
                scroll.stop()
            }
            if available {
                showMessage("滚轮权限可用", "可以从「鼠标滚轮」菜单调整方向和速度。")
            } else {
                showMessage("无法接管滚轮", "请检查「隐私与安全性 → 输入监控」，然后退出并重新打开kintool。")
            }
        } else {
            requestAccessibility()
        }
    }

    @objc func toggleIcons() {
        if !collapsed {
            guard let dividerFrame = divider.button?.window?.frame,
                  let statusFrame = status.button?.window?.frame,
                  dividerFrame.midX < statusFrame.midX else {
                showMessage("请先摆放分隔线", "按住 ⌘ 拖动菜单栏中的分隔线，把它放在工具箱图标左边、要隐藏的图标右边。")
                return
            }
        }
        collapsed.toggle()
        divider.length = collapsed ? 10_000 : NSStatusItem.squareLength
    }

    @objc func openMenuBarSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Menu-Bar-Settings.extension"),
           NSWorkspace.shared.open(url) { return }
        showMessage("菜单栏设置", "打开「系统设置 → 菜单栏」，选择自动隐藏和显示菜单栏的方式。")
    }

    @objc private func showFinderHelp() {
        showMessage("Finder 右键服务", """
            选中文件或文件夹，右键打开「服务」，即可复制绝对路径、新建纯文本或在所在文件夹打开终端。
            
            若菜单里没有这些项目，可将kintool放进「应用程序」后重新打开，再到「系统设置 → 键盘 → 键盘快捷键 → 服务」启用。
            """)
    }

    func showMessage(_ title: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    // Accessory apps have no storyboard-provided menu. A responder-chain Edit
    // menu lets AppKit text fields handle the standard keyboard equivalents.
    func installApplicationMenu() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }

        let app = submenu("kintool")
        app.addItem(withTitle: "显示软件界面", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "退出 kintool", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = submenu("窗口")
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = main
    }

    @objc func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsController(toolkit: self) }
        settingsWindow?.showWindow(nil)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
