import AppKit
import ApplicationServices
import Carbon
import UniformTypeIdentifiers

@MainActor
final class SystemTools: NSObject {
    let quickSwitches = QuickSwitches()
    let power = BatteryTools()
    private let uninstallHistory = AppUninstallHistory()
    private(set) var dimmingEnabled = false
    private static let dimmingExceptionsKey = "dimmingExceptions"

    var dimmingExceptions: [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.dimmingExceptionsKey) as? [String: String] ?? [:]
    }

    var dimmingPausedApp: String? {
        guard dimmingEnabled, let identifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        return dimmingExceptions[identifier]
    }

    func chooseDimmingExceptions() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.application]
        picker.allowsMultipleSelection = true
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.prompt = "加入例外"
        guard picker.runModal() == .OK else { return }
        var updated = dimmingExceptions
        for url in picker.urls {
            guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { continue }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            updated[identifier] = name
        }
        UserDefaults.standard.set(updated, forKey: Self.dimmingExceptionsKey)
        refreshDimming()
    }

    func removeDimmingException(_ identifier: String) {
        var updated = dimmingExceptions
        updated.removeValue(forKey: identifier)
        UserDefaults.standard.set(updated, forKey: Self.dimmingExceptionsKey)
        refreshDimming()
    }

    var fadeInDimming: Bool {
        get { UserDefaults.standard.bool(forKey: "fadeInDimming") }
        set { UserDefaults.standard.set(newValue, forKey: "fadeInDimming") }
    }
    var dimmingStrength: Double {
        get { (UserDefaults.standard.object(forKey: "dimmingStrength") as? Double ?? 0.42).clampedDimming }
        set { UserDefaults.standard.set(newValue.clampedDimming, forKey: "dimmingStrength"); refreshDimming() }
    }
    var dimmingColor: NSColor {
        get {
            let rgb = UserDefaults.standard.integer(forKey: "dimmingRGB")
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        set {
            guard let color = newValue.usingColorSpace(.sRGB) else { return }
            func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
            let rgb = (byte(color.redComponent) << 16) | (byte(color.greenComponent) << 8) | byte(color.blueComponent)
            UserDefaults.standard.set(rgb, forKey: "dimmingRGB")
            refreshDimming()
        }
    }
    var dimmingAllAppWindows: Bool {
        get { UserDefaults.standard.bool(forKey: "dimmingAllAppWindows") }
        set { UserDefaults.standard.set(newValue, forKey: "dimmingAllAppWindows"); refreshDimming() }
    }
    var dimmingDisplayMode: DimmingDisplayMode {
        get { DimmingDisplayMode(rawValue: UserDefaults.standard.integer(forKey: "dimmingDisplayMode")) ?? .dimOtherDisplays }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "dimmingDisplayMode"); refreshDimming() }
    }
    private var dimmingTimer: Timer?
    private var shades: [NSPanel] = []
    private var lockedSource: TISInputSource?
    private var lockedSourceID: String?
    private var inputTimer: Timer?
    private var pendingInputRule: DispatchWorkItem?
    private static let inputRulesKey = "appInputSourceRules"

    var inputRules: [AppInputRule] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.inputRulesKey) else { return [] }
            return (try? PropertyListDecoder().decode([AppInputRule].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? PropertyListEncoder().encode(newValue), forKey: Self.inputRulesKey)
            startInputRules()
        }
    }

    func startInputRules() {
        let workspace = NSWorkspace.shared
        workspace.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if !inputRules.isEmpty {
            workspace.notificationCenter.addObserver(self, selector: #selector(frontApplicationChanged),
                                                      name: NSWorkspace.didActivateApplicationNotification, object: nil)
        }
        scheduleInputRule()
    }

    @objc private func frontApplicationChanged() { scheduleInputRule() }

    private func scheduleInputRule() {
        pendingInputRule?.cancel()
        pendingInputRule = nil
        guard !inputLocked, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let identifier = front.bundleIdentifier,
              let rule = inputRules.first(where: { $0.id == identifier }) else { return }
        let pid = front.processIdentifier
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.inputLocked,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
               self.sourceID(current) == rule.sourceID { return }
            guard let source = self.selectableKeyboardSources().first(where: { self.sourceID($0) == rule.sourceID })
            else { return }
            _ = TISSelectInputSource(source)
        }
        pendingInputRule = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func selectableKeyboardSources() -> [TISInputSource] {
        let properties: [String: Any] = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true,
        ]
        return TISCreateInputSourceList(properties as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    }

    func keyboardInputSources() -> [KeyboardInputSource] {
        selectableKeyboardSources().compactMap { source in
            guard let id = sourceID(source) else { return nil }
            let name = sourceString(source, kTISPropertyLocalizedName) ?? id
            return KeyboardInputSource(id: id, name: name)
        }
    }

    func chooseInputRuleApp(sourceID: String) {
        guard keyboardInputSources().contains(where: { $0.id == sourceID }) else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.application]
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.prompt = "添加规则"
        guard picker.runModal() == .OK, let url = picker.url,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
              identifier != Bundle.main.bundleIdentifier else { return }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        if inputRules.contains(where: { $0.id == identifier }) {
            showError("此应用已有输入法规则，可在列表中修改。")
            return
        }
        inputRules.append(AppInputRule(id: identifier, appName: name, sourceID: sourceID))
    }

    func changeInputRule(_ identifier: String, sourceID: String) {
        guard keyboardInputSources().contains(where: { $0.id == sourceID }),
              let index = inputRules.firstIndex(where: { $0.id == identifier }) else { return }
        inputRules[index].sourceID = sourceID
    }

    func removeInputRule(_ identifier: String) { inputRules.removeAll { $0.id == identifier } }

    func populate(_ menu: NSMenu) {
        let switches = NSMenu(title: "快捷开关")
        switches.delegate = quickSwitches
        itemWithSubmenu("快捷开关", switches, in: menu)

        let battery = NSMenu(title: "电池")
        battery.delegate = power
        itemWithSubmenu("电池", battery, in: menu)

        let apps = NSMenu(title: "XApp")
        apps.delegate = self
        itemWithSubmenu("XApp · 已安装应用", apps, in: menu)

        let haze = item("HazeOver · 调暗非焦点区域", #selector(toggleDimming))
        haze.state = dimmingEnabled ? .on : .off
        menu.addItem(haze)

        let input = item("InputLock · 锁定当前输入法", #selector(toggleInputLock))
        input.state = lockedSource == nil ? .off : .on
        menu.addItem(input)
    }

    func stop() {
        quickSwitches.stop()
        power.stop()
        stopDimming()
        stopInputLock()
        pendingInputRule?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    private func item(_ title: String, _ action: Selector? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func itemWithSubmenu(_ title: String, _ submenu: NSMenu, in menu: NSMenu) {
        let parent = item(title)
        parent.submenu = submenu
        menu.addItem(parent)
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    private func installedApps() -> [(name: String, url: URL)] {
        let fm = FileManager.default
        let roots = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
            + [URL(fileURLWithPath: "/System/Applications")]
        var seen = Set<URL>()
        var apps: [(name: String, url: URL)] = []
        for root in roots {
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries where url.pathExtension.lowercased() == "app" {
                entries.skipDescendants()
                let canonical = url.resolvingSymlinksInPath().standardizedFileURL
                guard (try? canonical.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      seen.insert(canonical).inserted else { continue }
                let name = FileManager.default.displayName(atPath: url.path)
                apps.append((name, url))
            }
        }
        return apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
    }

    @objc private func revealApp(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func canTrashApp(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let roots = ["/Applications", FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true).path]
        guard roots.contains(where: { path.hasPrefix($0 + "/") }),
              path == url.resolvingSymlinksInPath().standardizedFileURL.path,
              url.pathExtension.lowercased() == "app",
              let identifier = Bundle(url: url)?.bundleIdentifier,
              !identifier.lowercased().hasPrefix("com.apple.") else { return false }
        return true
    }

    @objc private func trashApp(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, canTrashApp(url),
              let id = Bundle(url: url)?.bundleIdentifier,
              let identity = appFileIdentity(at: url) else {
            showError("此应用不能移到废纸篓")
            return
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            showError("请先退出要卸载的应用")
            return
        }

        let hasOtherCopies = otherAppExists(id: id, except: url)
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        let scan = hasOtherCopies ? AppLeftovers.Scan() : AppLeftovers.scan(bundleID: id, library: library)
        let name = FileManager.default.displayName(atPath: url.path)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "卸载「\(name)」"
        alert.informativeText = [url.path, hasOtherCopies
            ? "发现同一应用的其他副本，本次只卸载所选副本。"
            : "勾选要一并移到废纸篓的项目。应用支持数据和容器可能包含你的文档。"]
            .joined(separator: "\n\n")
        let controls = scan.entries.map { entry in
            let button = NSButton(checkboxWithTitle: entry.kind + " · " + entry.url.lastPathComponent,
                                  target: nil, action: nil)
            button.toolTip = entry.url.path
            button.setAccessibilityHelp(entry.url.path)
            return button
        }
        var rows: [NSView] = controls
        if controls.isEmpty && !hasOtherCopies {
            rows.append(NSTextField(labelWithString: "未发现可选的精确匹配项目。"))
        }
        if !scan.unavailable.isEmpty {
            let label = NSTextField(labelWithString: "有 \(scan.unavailable.count) 个位置无法验证，已跳过。")
            label.toolTip = scan.unavailable.map(\.path).joined(separator: "\n")
            rows.append(label)
        }
        if !rows.isEmpty {
            let stack = NSStackView(views: rows)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
            alert.accessoryView = stack
        }

        alert.addButton(withTitle: "取消")
        let move = alert.addButton(withTitle: "移到废纸篓")
        move.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        guard canTrashApp(url), identity.isEqual(appFileIdentity(at: url)),
              Bundle(url: url)?.bundleIdentifier == id,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            showError("应用已启动或身份发生变化，已取消卸载")
            return
        }

        let selected = zip(scan.entries, controls).compactMap { $1.state == .on ? $0 : nil }
        let mayClean = selected.isEmpty || !otherAppExists(id: id, except: url)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            showError("无法将应用移到废纸篓：\(error.localizedDescription)")
            return
        }
        let failed: [String]
        if mayClean {
            failed = selected.compactMap { entry -> String? in
                guard entry.stillMatches() else { return entry.url.path }
                do {
                    try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
                    return nil
                } catch {
                    return entry.url.path + " · " + error.localizedDescription
                }
            }
        } else {
            failed = selected.map { $0.url.path }
        }

        var notices: [String] = []
        do {
            try uninstallHistory.record(AppUninstallRecord(date: .now, name: name, bundleID: id, originalPath: url.path,
                                                           movedDataItems: selected.count - failed.count,
                                                           skippedDataItems: failed.count))
        } catch {
            notices.append("无法保存本次卸载记录。")
        }
        if !mayClean {
            notices.append("检测到其他副本，未处理所选数据。")
        } else if !failed.isEmpty {
            notices.append((["以下项目未移到废纸篓。"] + failed).joined(separator: "\n"))
        }
        if !notices.isEmpty { showError((["应用已移到废纸篓。"] + notices).joined(separator: "\n")) }
    }

    @objc func showUninstallHistory() {
        let entries: [AppUninstallRecord]
        do { entries = try uninstallHistory.records() }
        catch { showError("无法读取卸载记录"); return }
        let alert = NSAlert()
        alert.messageText = "应用卸载记录"
        alert.informativeText = entries.isEmpty ? "通过 kintool 移到废纸篓的应用会显示在这里。"
            : "已记录最近 \(entries.count) 次卸载。"
        if !entries.isEmpty {
            let list = NSTextView.scrollableTextView()
            list.frame = NSRect(x: 0, y: 0, width: 520, height: 250)
            if let text = list.documentView as? NSTextView {
                text.isEditable = false
                text.string = entries.map { entry in
                    [
                        entry.date.formatted(date: .abbreviated, time: .shortened) + "  ·  " + entry.name,
                        entry.originalPath,
                        entry.bundleID,
                        "移到废纸篓的数据 \(entry.movedDataItems) 项，未移除 \(entry.skippedDataItems) 项",
                    ].joined(separator: "\n")
                }.joined(separator: "\n\n")
            }
            alert.accessoryView = list
        }
        alert.addButton(withTitle: "完成")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func otherAppExists(id: String, except url: URL) -> Bool {
        let selected = url.standardizedFileURL
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains {
            let path = $0.resolvingSymlinksInPath().standardizedFileURL
            return path != selected && FileManager.default.fileExists(atPath: path.path)
        }
    }

    private func appFileIdentity(at url: URL) -> NSObject? {
        let freshURL = URL(fileURLWithPath: url.path, isDirectory: true)
        return (try? freshURL.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    @objc func toggleDimming() { setDimming(!dimmingEnabled) }

    func setDimming(_ enabled: Bool) {
        guard enabled != dimmingEnabled else { return }
        if !enabled {
            stopDimming()
            return
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            showError("请在系统设置的「辅助功能」中授权，然后重新开启调暗")
            return
        }

        dimmingEnabled = true
        refreshDimming()
        dimmingTimer = repeatingTimer(every: 0.15) { [weak self] in self?.refreshDimming() }
    }

    private func stopDimming() {
        dimmingEnabled = false
        dimmingTimer?.invalidate()
        dimmingTimer = nil
        shades.forEach { $0.orderOut(nil) }
        shades.removeAll()
    }

    private func focusedWindowFrame(for app: NSRunningApplication, primaryTop: CGFloat) -> CGRect? {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        var windowValue: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(application, 0.08) == .success,
              AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &windowValue) == .success,
              let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
        let window = windowValue as! AXUIElement
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, CFGetTypeID(position) == AXValueGetTypeID(),
              let size, CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(x: origin.x, y: primaryTop - origin.y - dimensions.height,
                      width: dimensions.width, height: dimensions.height)
    }

    private func visibleWindows(primaryTop: CGFloat) -> [(pid: pid_t, frame: CGRect)] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard (row[kCGWindowLayer as String] as? Int) == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width > 80, rect.height > 48 else { return nil }
            return (pid, CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height))
        }
    }

    private func refreshDimming() {
        let screens = NSScreen.screens
        guard dimmingEnabled, dimmingStrength > 0,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier.flatMap({ dimmingExceptions[$0] }) == nil,
              let primary = screens.first,
              let focus = focusedWindowFrame(for: app, primaryTop: primary.frame.maxY),
              let focusedDisplay = DimmingDisplayMode.focusedDisplay(for: focus, among: screens.map(\.frame)) else {
            shades.forEach { $0.orderOut(nil) }
            return
        }

        let mode = dimmingDisplayMode
        let allWindows = dimmingAllAppWindows
        let strength = dimmingStrength
        let color = dimmingColor
        let scopedWindows = allWindows || mode == .perDisplay ? visibleWindows(primaryTop: primary.frame.maxY) : []
        let foreground = app.processIdentifier
        let frontAppFrames = allWindows ? scopedWindows.filter { $0.pid == foreground }.map(\.frame) : []
        let frames = screens.map(\.visibleFrame)
        while shades.count > frames.count {
            shades.removeLast().orderOut(nil)
        }
        while shades.count < frames.count {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let dimView = DimView()
            dimView.wantsLayer = true
            panel.contentView = dimView
            shades.append(panel)
        }

        for (index, pair) in zip(shades, frames).enumerated() {
            let (panel, frame) = pair
            if (mode == .onlyFocusedDisplay && index != focusedDisplay) || DimmingDisplayMode.coversScreen(focus, frame) {
                panel.orderOut(nil)
                continue
            }
            if panel.frame != frame { panel.setFrame(frame, display: false) }
            let view = panel.contentView as! DimView
            let focusedHere = focus.intersects(frame)
            var highlight: [CGRect] = []
            if focusedHere {
                highlight = [focus] + frontAppFrames
            } else if mode == .perDisplay, let front = scopedWindows.first(where: { $0.frame.intersects(frame) }) {
                highlight = allWindows ? scopedWindows.filter { $0.pid == front.pid }.map(\.frame) : [front.frame]
            }
            let openings = highlight.map { $0.intersection(frame) }.filter { !$0.isEmpty }
                .map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
            if view.openings != openings || view.strength != strength || view.tint != color {
                view.openings = openings
                view.strength = strength
                view.tint = color
                view.needsDisplay = true
            }
            if !panel.isVisible {
                let fade = fadeInDimming && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                panel.alphaValue = fade ? 0 : 1
                panel.orderFrontRegardless()
                if fade {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        panel.animator().alphaValue = 1
                    }
                }
            }
        }
    }

    var inputLocked: Bool { lockedSource != nil }

    @objc private func toggleInputLock() { setInputLock(!inputLocked) }

    func setInputLock(_ enabled: Bool) {
        guard enabled != inputLocked else { return }
        if !enabled {
            stopInputLock()
            scheduleInputRule()
            return
        }

        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = sourceID(source) else {
            showError("无法读取当前输入法")
            return
        }
        pendingInputRule?.cancel()
        lockedSource = source
        lockedSourceID = id
        inputTimer = repeatingTimer(every: 0.2) { [weak self] in self?.restoreInputSource() }
    }

    private func sourceID(_ source: TISInputSource) -> String? {
        sourceString(source, kTISPropertyInputSourceID)
    }

    private func sourceString(_ source: TISInputSource, _ property: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, property) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private func restoreInputSource() {
        guard let lockedSource, let lockedSourceID,
              let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let currentID = sourceID(current), currentID != lockedSourceID else { return }
        if TISSelectInputSource(lockedSource) != noErr {
            stopInputLock()
            scheduleInputRule()
        }
    }

    private func stopInputLock() {
        inputTimer?.invalidate()
        inputTimer = nil
        lockedSource = nil
        lockedSourceID = nil
    }

    private func repeatingTimer(every interval: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { timer in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

struct AppInputRule: Codable, Identifiable, Equatable {
    let id: String
    let appName: String
    var sourceID: String
}

struct KeyboardInputSource: Identifiable {
    let id: String
    let name: String
}

extension SystemTools: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(item("应用卸载记录…", #selector(showUninstallHistory)))
        menu.addItem(.separator())
        let apps = installedApps()
        if apps.isEmpty { menu.addItem(item("未找到已安装应用")) }
        for app in apps {
            let entry = item(app.name)
            entry.representedObject = app.url
            entry.toolTip = app.url.path
            let actions = NSMenu(title: app.name)
            let reveal = item("在 Finder 中显示", #selector(revealApp(_:)))
            reveal.representedObject = app.url
            actions.addItem(reveal)
            if canTrashApp(app.url) {
                let trash = item("移到废纸篓…", #selector(trashApp(_:)))
                trash.representedObject = app.url
                actions.addItem(trash)
            }
            entry.submenu = actions
            menu.addItem(entry)
        }
    }
}

enum DimmingDisplayMode: Int, CaseIterable, Identifiable {
    case dimOtherDisplays, perDisplay, onlyFocusedDisplay

    static func focusedDisplay(for window: CGRect, among screens: [CGRect]) -> Int? {
        var focused: Int?
        var largest: CGFloat = 0
        for (index, screen) in screens.enumerated() {
            let overlap = window.intersection(screen)
            guard !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > largest {
                largest = area
                focused = index
            }
        }
        return focused
    }

    static func coversScreen(_ window: CGRect, _ screen: CGRect) -> Bool {
        window.insetBy(dx: -1, dy: -1).contains(screen)
    }

    var id: Self { self }
    var title: String {
        switch self {
        case .dimOtherDisplays: "调暗其他显示器"
        case .perDisplay: "各屏保留前景窗口"
        case .onlyFocusedDisplay: "只调暗焦点所在屏幕"
        }
    }
}

private extension Double {
    var clampedDimming: Double { isFinite ? min(1, max(0, self)) : 0.42 }
}

private final class DimView: NSView {
    var openings: [CGRect] = []
    var strength: Double = 0.42
    var tint = NSColor.black

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setBlendMode(.copy)
        context.setFillColor(tint.withAlphaComponent(strength).cgColor)
        context.fill(bounds)
        context.setBlendMode(.clear)
        context.fill(openings)
    }
}
