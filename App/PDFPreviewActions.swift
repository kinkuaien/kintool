import AppKit
import UniformTypeIdentifiers

extension Toolkit {
    var pdfPreviewEnabled: Bool { finderMenuPreferences.pdfPreviewEnabled }

    func setPDFPreviewEnabled(_ enabled: Bool) {
        var preferences = finderMenuPreferences
        preferences.pdfPreviewEnabled = enabled
        guard saveFinderMenuPreferences(preferences) else { return }
        if enabled {
            pdfShortcut.resume()
        } else {
            pdfShortcut.stop()
            pdfPreview.close()
        }
    }

    func previewPDF(_ file: URL) {
        guard pdfPreviewEnabled else {
            showMessage("PDF 预览已关闭", "可在 kintool 设置的「PDF 预览」页重新开启。")
            return
        }
        pdfPreview.show(file) { showMessage("无法预览 PDF", $0) }
    }

    func openPDFPreview(preferFinderSelection: Bool = false) {
        guard pdfPreviewEnabled, NSApp.modalWindow == nil else { return }
        if preferFinderSelection, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
           let file = selectedFinderPDF() {
            previewPDF(file)
            return
        }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "预览"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let file = panel.url { previewPDF(file) }
    }

    private func selectedFinderPDF() -> URL? {
        let script = NSAppleScript(source: """
        with timeout of 5 seconds
            tell application id "com.apple.finder"
                set chosenItems to selection
                if (count of chosenItems) is not 1 then return ""
                set chosenItem to item 1 of chosenItems
                if (name extension of chosenItem as text) is not "pdf" then return ""
                return POSIX path of (chosenItem as alias)
            end tell
        end timeout
        """)
        guard let path = script?.executeAndReturnError(nil).stringValue, path.hasPrefix("/") else { return nil }
        let file = URL(fileURLWithPath: path)
        return FinderCommand.isPDF(file) ? file : nil
    }
}
