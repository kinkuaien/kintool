import AppKit
import CoreGraphics

@MainActor
final class DisplayResolution {
    func choose() throws {
        let displays = NSScreen.screens.compactMap { screen -> (String, CGDirectDisplayID)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return (screen.localizedName, number.uint32Value)
        }
        guard !displays.isEmpty else { throw Failure.unavailable }
        let displayIndex: Int
        if displays.count == 1 {
            displayIndex = 0
        } else {
            let names = displays.enumerated().map { "\($0.offset + 1) · \($0.element.0)" }
            guard let selected = select("选择显示器", from: names, initial: 0) else { return }
            displayIndex = selected
        }
        let id = displays[displayIndex].1
        guard let current = CGDisplayCopyDisplayMode(id),
              let available = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] else {
            throw Failure.unavailable
        }
        let filtered = available.filter { $0.isUsableForDesktopGUI() }
        var modes = [current]
        var titles = [label(current)]
        for mode in filtered.sorted(by: { $0.width < $1.width }) {
            let title = label(mode)
            if !titles.contains(title) {
                titles.append(title)
                modes.append(mode)
            }
        }
        guard modes.count > 1 else { throw Failure.unavailable }
        titles[0] += " · 当前"
        guard let choice = select("显示分辨率", from: titles, initial: 0), choice != 0 else { return }

        try apply(modes[choice], to: id)
        let alert = NSAlert()
        alert.messageText = "保留 \(titles[choice])？"
        alert.informativeText = "15 秒内未确认会恢复之前的显示设置。"
        alert.addButton(withTitle: "恢复")
        alert.addButton(withTitle: "保留")
        let timer = Timer(timeInterval: 15, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        let response = alert.runModal()
        timer.invalidate()
        if response != .alertSecondButtonReturn { try apply(current, to: id) }
    }

    private func label(_ mode: CGDisplayMode) -> String {
        let size = "\(mode.width) × \(mode.height)"
        let scale = mode.pixelWidth > mode.width ? " HiDPI" : ""
        let rate = mode.refreshRate > 0 ? String(format: " · %.1f Hz", mode.refreshRate) : ""
        return size + scale + rate
    }

    private func select(_ title: String, from options: [String], initial: Int) -> Int? {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 315, height: 26))
        picker.addItems(withTitles: options)
        picker.selectItem(at: initial)
        let sheet = NSAlert()
        sheet.messageText = title
        sheet.accessoryView = picker
        sheet.addButton(withTitle: "继续")
        sheet.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard sheet.runModal() == .alertFirstButtonReturn,
              options.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return picker.indexOfSelectedItem
    }

    private func apply(_ mode: CGDisplayMode, to display: CGDirectDisplayID) throws {
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { throw Failure.unavailable }
        guard CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(configuration)
            throw Failure.unavailable
        }
        guard CGCompleteDisplayConfiguration(configuration, .forSession) == .success else { throw Failure.unavailable }
    }

    private enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "该显示器当前没有可切换的模式，或 macOS 拒绝了分辨率更改。" }
    }
}
