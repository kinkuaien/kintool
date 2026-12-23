import AppKit

final class PlainTextPasteboard {
    private let board: NSPasteboard
    private var original: [NSPasteboardItem] = []
    private var temporaryChange: Int?
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let maxSnapshotBytes = 64 * 1024 * 1024

    init(_ board: NSPasteboard) { self.board = board }

    static func extractText(_ string: String?, rtf: @autoclosure () -> Data?) -> String? {
        if let string, !string.isEmpty { return string }
        guard let rtf = rtf(), rtf.count <= Self.maxSnapshotBytes,
              let document = NSAttributedString(rtf: rtf, documentAttributes: nil) else { return nil }
        let text = document.string.replacingOccurrences(of: "\u{fffc}", with: "")
        return text.isEmpty ? nil : text
    }

    func readText() -> (text: String, change: Int)? {
        let change = board.changeCount
        let items = change == temporaryChange ? original : (board.pasteboardItems ?? [])
        guard items.count == 1, let item = items.first, !item.types.contains(.fileURL),
              let text = Self.extractText(item.string(forType: .string), rtf: item.data(forType: .rtf)),
              board.changeCount == change else { return nil }
        return (text, change)
    }

    func putTemporaryText(_ text: String, ifUnchanged change: Int) -> Bool {
        guard board.changeCount == change else { return false }
        if temporaryChange != change {
            guard let snapshot = snapshot(change: change) else { return false }
            original = snapshot
        }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: Self.transient)
        guard board.changeCount == change else { return false }
        temporaryChange = board.clearContents()
        guard board.writeObjects([item]) else { _ = restore(); return false }
        temporaryChange = board.changeCount
        return true
    }

    @discardableResult
    func restore() -> Bool {
        defer {
            original = []
            temporaryChange = nil
        }
        guard board.changeCount == temporaryChange else { return false }
        board.clearContents()
        return original.isEmpty || board.writeObjects(original)
    }

    private func snapshot(change: Int) -> [NSPasteboardItem]? {
        // File promises depend on the original owner, even when their bytes can be read.
        let promiseTypes = Set(NSFilePromiseReceiver.readableDraggedTypes.map(NSPasteboard.PasteboardType.init(rawValue:)))
        let currentItems = board.pasteboardItems ?? []
        guard !currentItems.isEmpty || board.types?.isEmpty != false else { return nil }
        var remaining = Self.maxSnapshotBytes
        var copies: [NSPasteboardItem] = []
        for current in currentItems {
            let copy = NSPasteboardItem()
            for type in current.types {
                guard !promiseTypes.contains(type), let data = current.data(forType: type),
                      data.count <= remaining, copy.setData(data, forType: type) else { return nil }
                remaining -= data.count
            }
            copies.append(copy)
        }
        return board.changeCount == change ? copies : nil
    }
}
