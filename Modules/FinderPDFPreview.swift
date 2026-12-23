import AppKit
import QuickLookUI

@MainActor
final class FinderPDFPreview: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var preview: QLPreviewView?

    func show(_ file: URL, onError: (String) -> Void) {
        let target = file.resolvingSymlinksInPath()
        guard file.isFileURL, FinderCommand.isPDF(file), FinderCommand.isPDF(target),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: target.path) else {
            onError("请选择一个可读取的 PDF 文件。")
            return
        }

        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 760, height: 660)
            guard let view = QLPreviewView(frame: frame, style: .normal) else {
                onError("macOS 无法打开快速查看窗口。")
                return
            }
            let panel = PDFPreviewWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                                         backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.minSize = NSSize(width: 380, height: 300)
            panel.delegate = self
            panel.contentView = view
            panel.center()
            window = panel
            preview = view
        }

        window?.title = "PDF 预览 · " + file.lastPathComponent
        preview?.previewItem = target as NSURL
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        // The embedded Quick Look view releases its item when the window closes.
        preview = nil
        window = nil
    }
}

private final class PDFPreviewWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
