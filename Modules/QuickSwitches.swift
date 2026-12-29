import AppKit
import ApplicationServices
import Carbon
import IOKit.pwr_mgt

@MainActor
final class QuickSwitches: NSObject, NSMenuDelegate {
    private var systemSleep: IOPMAssertionID?
    private var displaySleep: IOPMAssertionID?
    private var awakeTimer: Timer?
    private var hiddenApps: [NSRunningApplication] = []
    private let cleaner = ScreenCleaning()
    private let keyboardLock = KeyboardCleaningLock()
    private let resolution = DisplayResolution()
    private var micRestore: (control: MicrophoneControl, value: UInt32)?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let focus = FocusStatus.read()
        let microphone = microphoneStatus
        for (title, selector, state) in [
            ("防止系统闲置睡眠", #selector(toggleSystem), systemSleep != nil),
            ("保持屏幕常亮", #selector(toggleDisplay), displaySleep != nil),
            ("启动屏幕保护程序", #selector(startScreenSaver), false),
            ("让显示器休眠", #selector(sleepDisplay), false),
            ("锁定屏幕", #selector(lockScreen), false),
            ("屏幕清洁（60 秒）", #selector(cleanScreen), false),
            (keyboardLocked ? "解锁键盘" : "锁定键盘（60 秒）…", #selector(toggleKeyboardLock), keyboardLocked),
            ("夜览", #selector(toggleNightShift), SwitchDisplayColor.nightShift.status() == true),
            ("原彩显示", #selector(toggleTrueTone), SwitchDisplayColor.trueTone.status() == true),
            ("深色模式", #selector(toggleDarkMode), darkMode),
            ("切换桌面图标", #selector(toggleDesktopIcons), false),
            ("切换桌面小组件", #selector(toggleDesktopWidgets), false),
            ("切换台前调度", #selector(toggleStageManager), false),
            ("能耗模式…", #selector(chooseEnergyMode), false),
            ("切换免打扰 · " + focus.title, #selector(toggleFocus), focus == .doNotDisturb),
            ("查看合盖状态…", #selector(showLidState), false),
            ("免打扰快捷指令…", #selector(controlFocus), false),
            ("自动隐藏程序坞", #selector(toggleDock), dockHidden),
            ("切换显示分辨率…", #selector(chooseResolution), false),
            ("切换 Finder 隐藏文件", #selector(toggleHiddenFiles), false),
            (windowsHidden ? "恢复隐藏的窗口" : "隐藏其他应用窗口", #selector(toggleWindows), windowsHidden),
            ("麦克风静音", #selector(toggleMute), microphone.muted),
            ("清空系统剪贴板…", #selector(clearClipboard), false),
            ("推出外接磁盘…", #selector(ejectDisk), false),
            ("连接蓝牙耳机…", #selector(openHeadphones), false),
            ("播放或暂停音乐…", #selector(playMusic), false),
            ("清理 Xcode 构建缓存…", #selector(cleanXcode), false),
            ("清倒废纸篓…", #selector(emptyTrash), false),
        ] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.state = state ? .on : .off
            if selector == #selector(toggleMute) { item.isEnabled = microphone.available }
            menu.addItem(item)
        }
        let duration = NSMenu(title: "限时保持唤醒")
        for minutes in [30, 60, 120] {
            let item = NSMenuItem(title: "\(minutes) 分钟", action: #selector(timedAwakeFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            duration.addItem(item)
        }
        let parent = NSMenuItem(title: duration.title, action: nil, keyEquivalent: "")
        parent.submenu = duration
        menu.addItem(parent)
    }

    var systemAwake: Bool { systemSleep != nil }
    var displayAwake: Bool { displaySleep != nil }

    @objc private func toggleSystem() { setSystemAwake(!systemAwake) }
    @objc private func toggleDisplay() { setDisplayAwake(!displayAwake) }

    func setSystemAwake(_ enabled: Bool) {
        if !enabled {
            awakeTimer?.invalidate()
            awakeTimer = nil
        }
        guard enabled != systemAwake else { return }
        systemSleep = toggle(systemSleep, type: kIOPMAssertionTypePreventUserIdleSystemSleep,
                             reason: "kintool · 防止系统闲置睡眠")
    }

    func setDisplayAwake(_ enabled: Bool) {
        guard enabled != displayAwake else { return }
        displaySleep = toggle(displaySleep, type: kIOPMAssertionTypePreventUserIdleDisplaySleep,
                              reason: "kintool · 保持屏幕常亮")
    }

    @objc func startScreenSaver() {
        let engine = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        guard NSWorkspace.shared.open(engine) else {
            report("无法启动屏幕保护程序")
            return
        }
    }

    @objc private func timedAwakeFromMenu(_ item: NSMenuItem) { timedAwake(item.tag) }

    func timedAwake(_ minutes: Int) {
        guard [30, 60, 120].contains(minutes) else { return }
        setSystemAwake(true)
        guard systemAwake else { return }
        awakeTimer?.invalidate()
        awakeTimer = .scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSystemAwake(false) }
        }
    }

    @objc func sleepDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.terminationHandler = { [weak self] completed in
            guard completed.terminationStatus != 0 else { return }
            DispatchQueue.main.async { self?.report("系统未能让显示器休眠") }
        }
        do { try process.run() } catch { report("无法让显示器休眠", error.localizedDescription) }
    }

    @objc func lockScreen() { postKey(kVK_ANSI_Q, flags: [.maskControl, .maskCommand]) }

    @objc func toggleHiddenFiles() {
        guard CGPreflightPostEventAccess() else { requestKeyboardPermission(); return }
        guard NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) else {
            report("无法打开 Finder")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
                self?.report("Finder 未处于前台", "打开 Finder 窗口后，可按 ⇧⌘. 切换隐藏文件。")
                return
            }
            self?.postKey(kVK_ANSI_Period, flags: [.maskShift, .maskCommand])
        }
    }

    private func postKey(_ key: Int, flags: CGEventFlags) {
        guard CGPreflightPostEventAccess() else { requestKeyboardPermission(); return }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func requestKeyboardPermission() {
        _ = CGRequestPostEventAccess()
        report("此开关需要辅助功能权限", "授权后重新触发此开关。")
    }

    @objc func cleanScreen() { cleaner.start() }

    var keyboardLocked: Bool { keyboardLock.active }

    @objc func toggleKeyboardLock() {
        if keyboardLocked { keyboardLock.stop(); return }
        guard AXIsProcessTrusted() && CGPreflightListenEventAccess() else {
            let alert = NSAlert()
            alert.messageText = "键盘锁定需要系统权限"
            alert.informativeText = "在「隐私与安全性」中允许 kintool 的辅助功能和输入监控后，再开启键盘锁定。"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "锁定键盘 60 秒？"
        alert.informativeText = "按 Esc、用鼠标选择「解锁键盘」，或等待 60 秒可解除。"
        alert.addButton(withTitle: "锁定")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !keyboardLock.start() { report("系统未允许锁定键盘") }
    }

    @objc func chooseResolution() {
        do { try resolution.choose() }
        catch { report("无法切换分辨率", error.localizedDescription) }
    }

    var darkMode: Bool { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    var dockHidden: Bool { UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "autohide") ?? false }

    @objc private func toggleDarkMode() { setDarkMode(!darkMode) }
    @objc private func toggleDock() { setDockHidden(!dockHidden) }

    func setDarkMode(_ enabled: Bool) {
        runSystemEvents("set dark mode of appearance preferences to \(enabled)", title: "无法切换深色模式")
    }

    func setDockHidden(_ enabled: Bool) {
        runSystemEvents("set autohide of dock preferences to \(enabled)", title: "无法切换程序坞自动隐藏")
    }

    private func runSystemEvents(_ command: String, title: String) {
        runScript("tell application \"System Events\" to " + command, title: title)
    }

    func runScript(_ source: String, title: String) {
        var error: NSDictionary?
        let script = NSAppleScript(source: source)
        if script?.executeAndReturnError(&error) == nil,
           (error?[NSAppleScript.errorNumber] as? Int) != -128 {
            report(title, error?[NSAppleScript.errorMessage] as? String ?? "请检查「隐私与安全性 → 自动化」。")
        }
    }

    var windowsHidden: Bool { hiddenApps.contains { !$0.isTerminated && $0.isHidden } }

    @objc func toggleWindows() {
        if windowsHidden { restoreHiddenApps(); return }
        let ownID = ProcessInfo.processInfo.processIdentifier
        hiddenApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated && $0.processIdentifier != ownID
        }.filter { $0.hide() }
    }

    private func restoreHiddenApps() {
        for app in hiddenApps where !app.isTerminated && app.isHidden { _ = app.unhide() }
        hiddenApps.removeAll()
    }

    var microphoneStatus: (available: Bool, muted: Bool) {
        guard let control = MicrophoneControl.current() else { return (micRestore != nil, micRestore != nil) }
        return (true, control.value() == control.mutedValue)
    }

    @objc func toggleMute() { setMicrophoneMuted(!microphoneStatus.muted) }

    func setMicrophoneMuted(_ enabled: Bool) {
        if let restore = micRestore {
            if restore.control.value() == restore.control.mutedValue && !restore.control.set(restore.value) {
                report("无法恢复麦克风的输入音量")
                return
            }
            micRestore = nil
            if !enabled { return }
        }
        guard let control = MicrophoneControl.current(), let original = control.value() else {
            report("此麦克风没有可写的静音或输入音量控制")
            return
        }
        let target = enabled ? control.mutedValue : (control.isMuteProperty ? 0 : Float32(0.5).bitPattern)
        guard original != target else { return }
        guard control.set(target) else { report("无法更改麦克风静音"); return }
        if enabled && !control.isMuteProperty { micRestore = (control, original) }
    }

    @objc func clearClipboard() {
        let alert = NSAlert()
        alert.messageText = "清空当前系统剪贴板？"
        alert.informativeText = "kintool 已保存的剪贴板历史可在历史菜单中单独管理。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { NSPasteboard.general.clearContents() }
    }

    @objc func ejectDisk() {
        let keys: Set<URLResourceKey> = [.volumeIsEjectableKey, .volumeIsInternalKey, .volumeLocalizedNameKey]
        let volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: .skipHiddenVolumes) ?? []).filter {
            guard let info = try? $0.resourceValues(forKeys: keys) else { return false }
            return info.volumeIsEjectable == true && info.volumeIsInternal == false
        }
        guard !volumes.isEmpty else { report("未发现可推出的外接宗卷"); return }

        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        for url in volumes {
            let item = NSMenuItem(title: url.lastPathComponent, action: nil, keyEquivalent: "")
            picker.menu?.addItem(item)
        }
        picker.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = "推出外接磁盘"
        alert.accessoryView = picker
        alert.addButton(withTitle: "推出")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
              volumes.indices.contains(picker.indexOfSelectedItem) else { return }
        let selected = volumes[picker.indexOfSelectedItem]
        let info = try? selected.resourceValues(forKeys: keys)
        guard info?.volumeIsInternal == false, info?.volumeIsEjectable == true else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: selected) }
            catch { DispatchQueue.main.async { self.report("无法推出磁盘", error.localizedDescription) } }
        }
    }

    private func toggle(_ current: IOPMAssertionID?, type: String, reason: String) -> IOPMAssertionID? {
        if let current {
            guard IOPMAssertionRelease(current) == kIOReturnSuccess else {
                report("无法解除防睡眠状态")
                return current
            }
            return nil
        }
        var assertion: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          reason as CFString, &assertion) == kIOReturnSuccess else {
            report("无法开启防睡眠")
            return nil
        }
        return assertion
    }

    func report(_ title: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func stop() {
        awakeTimer?.invalidate()
        cleaner.stop()
        keyboardLock.stop()
        restoreHiddenApps()
        if let restore = micRestore, restore.control.value() == restore.control.mutedValue {
            _ = restore.control.set(restore.value)
        }
        micRestore = nil
        for id in [systemSleep, displaySleep].compactMap({ $0 }) { IOPMAssertionRelease(id) }
        systemSleep = nil
        displaySleep = nil
    }
}
