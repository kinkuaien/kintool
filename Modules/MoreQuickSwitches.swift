import AppKit
import IOBluetooth

@MainActor
extension QuickSwitches {
    @objc func toggleDesktopIcons() {
        if #available(macOS 14, *) {
            toggleWindowManagerKey("StandardHideDesktopIcons")
        } else {
            report("桌面图标开关需要 macOS 14 或更高版本")
        }
    }

    @objc func toggleDesktopWidgets() {
        if #available(macOS 14, *) {
            let domain = "com.apple.WindowManager"
            let stageManager = CFPreferencesCopyAppValue("GloballyEnabled" as CFString, domain as CFString) as? Bool
            toggleWindowManagerKey(stageManager == true ? "StageManagerHideWidgets" : "StandardHideWidgets")
        } else {
            report("桌面小组件开关需要 macOS 14 或更高版本")
        }
    }

    @objc func toggleStageManager() { toggleWindowManagerKey("GloballyEnabled") }

    private func toggleWindowManagerKey(_ key: String) {
        let domain = "com.apple.WindowManager" as CFString
        let key = key as CFString
        let current = CFPreferencesCopyAppValue(key, domain) as? Bool ?? false
        CFPreferencesSetAppValue(key, current ? kCFBooleanFalse : kCFBooleanTrue, domain)
        if !CFPreferencesAppSynchronize(domain) { report("无法保存桌面设置") }
    }

    @objc func chooseEnergyMode() {
        let profiles = EnergyProfile.read()
        guard !profiles.isEmpty else { report("无法读取此 Mac 的能耗设置"); return }
        let choices = profiles.flatMap { profile in
            EnergyProfile.Mode.allCases.compactMap { mode -> (String, String)? in
                guard let command = profile.command(for: mode) else { return nil }
                let label = profile.source.title + " · " + mode.title + (profile.mode == mode ? "（当前）" : "")
                return (label, command)
            }
        }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 330, height: 26))
        picker.addItems(withTitles: choices.map { $0.0 })
        let alert = NSAlert()
        alert.messageText = "能耗模式"
        alert.informativeText = "选择要调整的电源与模式。macOS 会要求管理员授权。"
        alert.accessoryView = picker
        alert.addButton(withTitle: "更改")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, choices.indices.contains(picker.indexOfSelectedItem) else { return }
        let command = choices[picker.indexOfSelectedItem].1
        runScript("do shell script \"\(command)\" with administrator privileges", title: "无法更改能耗模式")
    }

    @objc func showLidState() {
        guard let state = LidSleepStatus.read() else {
            report("此 Mac 未报告盖板状态")
            return
        }
        report(state.title, state.detail)
    }

    @objc func toggleFocus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if !FocusSwitch.toggleFromClock() { self?.controlFocus() }
        }
    }

    @objc func controlFocus() {
        let defaults = UserDefaults.standard
        let key = "QuickSwitches.focusShortcut"
        let current = defaults.string(forKey: key) ?? ""
        let alert = NSAlert()
        alert.messageText = "免打扰"
        alert.informativeText = "无法通过菜单栏时钟切换时，可以运行 Apple「快捷指令」中已配置的免打扰指令。开启 kintool 的辅助功能权限后，也可重试直接切换。"
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        name.stringValue = current
        name.placeholderString = "快捷指令名称"
        alert.accessoryView = name
        alert.addButton(withTitle: "运行")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let selected = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return }
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "run-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: selected)]
        guard let address = url.url, NSWorkspace.shared.open(address) else {
            report("无法打开快捷指令")
            return
        }
        defaults.set(selected, forKey: key)
    }

    @objc func openHeadphones() {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter { device in
            let classCode = device.classOfDevice
            let major = (classCode >> 8) & 0x1f
            let minor = (classCode >> 2) & 0x3f
            return major == 4 && [1, 2, 5, 6, 7, 8].contains(minor)
        }
        guard !devices.isEmpty else {
            report("未找到已配对的蓝牙耳机", "先在 macOS 蓝牙设置中配对耳机。")
            return
        }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 330, height: 26))
        for (index, device) in devices.enumerated() {
            let name = device.name ?? "蓝牙音频设备"
            picker.addItem(withTitle: "\(index + 1). \(name) · \(device.isConnected() ? "已连接" : "未连接")")
        }
        let alert = NSAlert()
        alert.messageText = "蓝牙耳机"
        alert.informativeText = "选择设备，再连接或断开。"
        alert.accessoryView = picker
        alert.addButton(withTitle: "连接或断开")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, devices.indices.contains(picker.indexOfSelectedItem),
              let address = devices[picker.indexOfSelectedItem].addressString else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let device = IOBluetoothDevice(addressString: address), device.isPaired() else { return }
            let status = device.isConnected() ? device.closeConnection() : device.openConnection()
            if status != kIOReturnSuccess {
                DispatchQueue.main.async { self.report("耳机连接操作未完成", "macOS 返回错误 \(status)。") }
            }
        }
    }

    @objc func playMusic() {
        let alert = NSAlert()
        alert.messageText = "播放或暂停音乐"
        alert.addButton(withTitle: "Apple Music")
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil {
            alert.addButton(withTitle: "Spotify")
        }
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        let id: String
        if answer == .alertFirstButtonReturn {
            id = "com.apple.Music"
        } else if answer == .alertSecondButtonReturn && alert.buttons.count == 3 {
            id = "com.spotify.client"
        } else {
            return
        }
        runScript("tell application id \"\(id)\" to playpause", title: "无法控制播放")
    }

    @objc func emptyTrash() {
        guard confirm("永久清倒废纸篓？", detail: "Finder 将移除当前废纸篓中的项目，此操作无法撤销。",
                      button: "永久清倒") else { return }
        runScript("tell application id \"com.apple.finder\" to empty trash", title: "无法清倒废纸篓")
    }

    @objc func cleanXcode() {
        let base = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
            .appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileResourceIdentifierKey]
        guard base.standardizedFileURL.path == base.resolvingSymlinksInPath().standardizedFileURL.path else {
            report("Xcode 缓存目录是链接", base.path)
            return
        }
        do {
            let cache = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: Array(keys),
                                                                    options: .skipsHiddenFiles)
            let eligible = try cache.compactMap { url -> (URL, NSObject)? in
                let info = try url.resourceValues(forKeys: keys)
                guard info.isDirectory == true, info.isSymbolicLink == false,
                      let id = info.fileResourceIdentifier as? NSObject else { return nil }
                return (url, id)
            }
            guard !eligible.isEmpty else { report("没有可清理的 Xcode 构建缓存"); return }
            guard confirm("将 \(eligible.count) 个 Xcode 构建缓存目录移到废纸篓？",
                          detail: base.path + "\n" + eligible.prefix(12).map { $0.0.lastPathComponent }.joined(separator: "\n"),
                          button: "移到废纸篓") else { return }
            var failures = [String]()
            for (url, identity) in eligible {
                do {
                    let fresh = URL(fileURLWithPath: url.path)
                    let state = try fresh.resourceValues(forKeys: keys)
                    guard fresh.path == fresh.resolvingSymlinksInPath().path,
                          state.isDirectory == true, state.isSymbolicLink == false,
                          identity.isEqual(state.fileResourceIdentifier as? NSObject) else {
                        failures.append(url.lastPathComponent)
                        continue
                    }
                    try FileManager.default.trashItem(at: fresh, resultingItemURL: nil)
                } catch { failures.append(url.lastPathComponent) }
            }
            if !failures.isEmpty { report("部分 Xcode 缓存未移除", failures.joined(separator: "\n")) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            report("没有找到默认位置的 Xcode 构建缓存")
        } catch {
            report("无法读取 Xcode 构建缓存", error.localizedDescription)
        }
    }

    @objc func toggleNightShift() { toggleDisplayColor(.nightShift) }
    @objc func toggleTrueTone() { toggleDisplayColor(.trueTone) }

    private func toggleDisplayColor(_ color: SwitchDisplayColor) {
        if !color.toggle() { report("当前显示器或系统无法切换" + color.title) }
    }

    private func confirm(_ title: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: button).hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
