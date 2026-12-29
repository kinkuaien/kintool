import AppKit
final class Selection: NSObject {
    let board = NSPasteboard.withUniqueName()
    let urls = [URL(fileURLWithPath: "/Users/Shared/文件 A"), URL(fileURLWithPath: "/Users/Shared/B.txt")]
    var didPreviewPDF = false
    var didPreviewArchive = false
    @objc func previewArchive() { didPreviewArchive = true }
    @objc func previewPDF() { didPreviewPDF = true }
    @objc func copyPaths() { ToolkitFinder.copy(urls, to: board) }
    @objc func copyNames() { ToolkitFinder.copy(urls, to: board, namesOnly: true) }
}
let app = NSApplication.shared
let selection = Selection()
defer { selection.board.releaseGlobally() }
let menu = ToolkitFinder.makeMenu(target: selection, commands: FinderCommand.actions(selectionCount: 2, isArchive: false, isFolderBackground: false))
let topActions = menu.items.filter { $0.submenu == nil }.compactMap { $0.action.map(NSStringFromSelector) }
precondition(topActions == ["acknowledgeSize", "copyPaths", "copyNames"])
let sizeItem = menu.items.first { $0.representedObject as? String == FinderCommand.showSize.rawValue }
precondition(sizeItem?.submenu == nil && sizeItem?.action == #selector(ToolkitFinder.acknowledgeSize))
precondition(sizeItem?.title.hasPrefix("kintool · 大小") == true)
precondition(menu.items.first?.representedObject as? String == FinderCommand.showSize.rawValue)
precondition(menu.items.contains { $0.submenu?.items.contains { ($0.representedObject as? String) == FinderCommand.showSize.rawValue } == true } == false)
menu.performActionForItem(at: menu.indexOfItem(withTarget: selection, andAction: #selector(Selection.copyPaths)))
precondition(selection.board.string(forType: .string) == selection.urls.map(\.path).joined(separator: "\n"))
menu.performActionForItem(at: menu.indexOfItem(withTarget: selection, andAction: #selector(Selection.copyNames)))
precondition(selection.board.string(forType: .string) == "文件 A\nB.txt")
precondition(FinderRequest(command: .copyNames, files: selection.urls).url == nil)
precondition(FinderMenuPreferences.normalizedPaths(["/Volumes/Kintool/Test/../", "/Volumes/Kintool",
                                                   "relative", "/", "/Users/Shared"]) == ["/Volumes/Kintool", "/Users/Shared"])
print("Finder menu action passed")

let files = selection.urls + [URL(fileURLWithPath: "/Users/Shared/A&B + 100%.zip")]
let request = FinderRequest(command: .sevenZip, files: files)
let decoded = request.url.flatMap(FinderRequest.decode)
precondition(decoded?.command == .sevenZip && decoded?.files.map(\.path) == files.map(\.path))
precondition(FinderRequest.decode(URL(string: "kintool-action://extract?path=relative")!) == nil)
precondition(FinderCommand.actions(selectionCount: 1, isArchive: true, isFolderBackground: false).contains(.extract))
for command in [FinderCommand.previewArchive, .extractHere, .template] {
    precondition(FinderRequest(command: command, files: [files[0]]).url.flatMap(FinderRequest.decode)?.command == command)
    precondition(FinderRequest(command: command, files: files).url == nil)
}
for command in [FinderCommand.copyTo, .moveTo, .renameBatch, .convertImage, .groupByFileName, .batchArchive, .addToShelf] {
    precondition(FinderRequest(command: command, files: files).url.flatMap(FinderRequest.decode)?.command == command)
}
let archiveMenu = ToolkitFinder.makeMenu(target: selection, commands: FinderCommand.actions(
    selectionCount: 1, isArchive: true, isFolderBackground: false))
let archiveItems = archiveMenu.items.first { $0.submenu?.title == "归档" }?.submenu?.items
precondition(archiveItems?.compactMap { $0.representedObject as? String } == ["zip", "encryptedZIP", "sevenZip", "quickZIP", "quick7z", "previewArchive", "extractHere", "extract"])
if let submenu = archiveMenu.items.first(where: { $0.submenu?.title == "归档" })?.submenu {
    let index = submenu.indexOfItem(withTarget: selection, andAction: #selector(Selection.previewArchive))
    precondition(index >= 0)
    submenu.item(at: index)?.representedObject = nil
    submenu.performActionForItem(at: index)
}
precondition(selection.didPreviewArchive)
precondition(ToolkitFinder.actionFiles(selection: [], target: files[0], inContainer: false) == [files[0]])
precondition(ToolkitFinder.actionFiles(selection: files, target: files[0], inContainer: false) == files)
precondition(ToolkitFinder.actionFiles(selection: files, target: files[0], inContainer: true) == [files[0]])
precondition(ToolkitFinder.actionFiles(selection: [], target: nil, inContainer: false).isEmpty)
let background = ToolkitFinder.makeMenu(target: selection, commands: FinderCommand.actions(
    selectionCount: 0, isArchive: false, isFolderBackground: true), folderBackground: true)
precondition(background.items.first { $0.representedObject as? String == "template" }?.tag == 1)
let batchItems = menu.items.first { $0.submenu?.title == "归档" }?.submenu?.items ?? []
precondition(batchItems.contains(where: { $0.representedObject as? String == "batchArchive" }))
let fileItems = menu.items.first { $0.submenu?.title == "文件操作" }?.submenu?.items ?? []
precondition(fileItems.contains(where: { $0.representedObject as? String == "groupByFileName" }))
precondition(fileItems.first(where: { $0.representedObject as? String == "addToShelf" })?.action == #selector(ToolkitFinder.addToShelf))
precondition(!FinderCommand.actions(selectionCount: 2, isArchive: false, isFolderBackground: false,
                                    allFiles: false).contains(.groupByFileName))
precondition(FinderCommand.actions(selectionCount: 2, isArchive: false, isFolderBackground: false,
                                   allFiles: false).contains(.addToShelf))
precondition(!FinderCommand.actions(selectionCount: 0, isArchive: false, isFolderBackground: true).contains(.addToShelf))
print("Finder request and menu routing passed")

let pdf = URL(fileURLWithPath: "/Users/Shared/课件 A&B.PDF", isDirectory: false)
let pdfActions = FinderCommand.actions(selectionCount: 1, isArchive: false, isFolderBackground: false,
                                       isPDF: FinderCommand.isPDF(pdf))
let pdfMenu = ToolkitFinder.makeMenu(target: selection, commands: pdfActions)
let pdfItem = pdfMenu.items.first { $0.representedObject as? String == FinderCommand.previewPDF.rawValue }
precondition(pdfItem?.title == "kintool · 预览 PDF")
precondition(pdfItem?.action == #selector(ToolkitFinder.previewPDF))
precondition(pdfItem?.submenu == nil)
pdfMenu.performActionForItem(at: pdfMenu.index(of: pdfItem!))
precondition(selection.didPreviewPDF)
precondition(!FinderCommand.actions(selectionCount: 2, isArchive: false, isFolderBackground: false,
                                    isPDF: true).contains(.previewPDF))
precondition(!FinderCommand.isPDF(URL(fileURLWithPath: "/Users/Shared/folder.pdf", isDirectory: true)))
let pdfRequest = FinderRequest(command: .previewPDF, files: [pdf])
precondition(pdfRequest.url.flatMap(FinderRequest.decode)?.files.first?.path == pdf.path)
precondition(FinderRequest(command: .previewPDF, files: [files[0]]).url == nil)
precondition(FinderRequest(command: .previewPDF, files: [pdf, pdf]).url == nil)
print("Finder PDF preview routing passed")

var preferences = FinderMenuPreferences()
precondition(Set(FinderCommand.generalCommands + FinderCommand.archiveCommands) == Set(FinderCommand.allCases))
preferences.setEnabled(false, for: .quickZIP)
preferences.setEnabled(false, for: .addToShelf)
preferences.pdfPreviewEnabled = false
precondition(!preferences.shows(.quickZIP) && preferences.shows(.zip))
precondition(!preferences.shows(.previewPDF) && preferences.isEnabled(.previewPDF))
let filtered = FinderCommand.actions(selectionCount: 1, isArchive: true, isFolderBackground: false)
    .filter(preferences.shows)
let filteredMenu = ToolkitFinder.makeMenu(target: selection, commands: filtered)
let filteredFileTools = filteredMenu.items.first { $0.submenu?.title == "文件操作" }?.submenu?.items
precondition(filteredFileTools?.contains(where: { $0.representedObject as? String == "addToShelf" }) == false)
let filteredArchives = filteredMenu.items.first { $0.submenu?.title == "归档" }?.submenu?.items
precondition(filteredArchives?.contains(where: { $0.representedObject as? String == "quickZIP" }) == false)
print("Finder menu visibility preferences passed")

let sizeFolder = FileManager.default.temporaryDirectory.appendingPathComponent("kintool-size-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: sizeFolder, withIntermediateDirectories: true)
try Data(repeating: 65, count: 4096).write(to: sizeFolder.appendingPathComponent("样本.txt"))
let empty = sizeFolder.appendingPathComponent("空目录", isDirectory: true)
try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
precondition(FileSizeReport.measure(empty).logical == 0)
precondition(FileSizeReport.measure(sizeFolder).logical == 4096)
let partial = MeasuredSize(logical: 10, files: 1, inaccessible: 1)
precondition(FileSizeReport.menuTitle(partial, count: 2, finished: true).contains("部分未读取"))
let sizedMenu = ToolkitFinder.makeMenu(target: selection, commands: [.showSize], sizeURLs: [sizeFolder])
let sizedItem = sizedMenu.items.first
precondition(sizedMenu.items.count == 1)
precondition(sizedItem?.submenu == nil)
precondition(sizedItem?.action == #selector(ToolkitFinder.acknowledgeSize))
precondition(sizedItem?.title.hasPrefix("kintool · 大小") == true)
let sizeDeadline = Date().addingTimeInterval(2)
while sizedItem?.title.contains("计算中") == true, Date() < sizeDeadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
precondition(sizedItem?.title.contains("计算中") == false)
precondition(sizedItem?.title.range(of: #"\d"#, options: .regularExpression) != nil)
let cachedMenu = ToolkitFinder.makeMenu(target: selection, commands: [.showSize], sizeURLs: [sizeFolder])
precondition(cachedMenu.items.first?.title == sizedItem?.title)
let missing = sizeFolder.appendingPathComponent("missing")
precondition(FileSizeReport.measureAll([missing]).inaccessible == 1)
try Data([12, 34]).write(to: missing)
precondition(FileSizeReport.measureAll([missing]).logical == 2)
precondition(FileSizeReport.measureAll([sizeFolder]).logical == 4098)
try Data([1, 2, 3]).write(to: missing)
precondition(FileSizeReport.measureAll([missing]).logical == 3)
precondition(FileSizeReport.measureAll([missing, sizeFolder.appendingPathComponent("样本.txt")]).logical == 4099)
precondition(FileSizeReport.measure(sizeFolder, shouldCancel: { true }).cancelled)
let link = sizeFolder.appendingPathComponent("loop")
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sizeFolder)
let withLink = FileSizeReport.measure(sizeFolder)
precondition(withLink.files == 3 && withLink.folders == 2 && withLink.inaccessible == 0)
precondition(FileSizeReport.measure(link).folders == 0)
precondition(FileSizeReport.measure(missing).logical == 3)
precondition(!ToolkitFinder.mayMeasureBackground(URL(fileURLWithPath: "/")))
precondition(!ToolkitFinder.mayMeasureBackground(URL(fileURLWithPath: "/Volumes/Example", isDirectory: true)))
precondition(ToolkitFinder.mayMeasureBackground(sizeFolder))
preferences.sizeOnly = true
precondition(FinderCommand.allCases.filter(preferences.shows) == [.showSize])
preferences.sizeOnly = false
precondition(!preferences.shows(.addToShelf) && preferences.shows(.copy))
var over = MeasuredSize(logical: .max)
over.add(MeasuredSize(logical: 2))
precondition(over.overflowed && FileSizeReport.menuTitle(over, count: 2, finished: true).contains("超出"))
print("Finder: selection, mount roots, size-only mode, invalidation, links, cancellation and overflow passed")
let sizedFile = sizeFolder.appendingPathComponent("样本.txt")
let fileMenu = ToolkitFinder.makeMenu(target: selection, commands: [.showSize], sizeURLs: [sizedFile])
precondition(fileMenu.items.first?.submenu == nil)
precondition(fileMenu.items.first?.action == #selector(ToolkitFinder.acknowledgeSize))
precondition(fileMenu.items.first?.title.hasPrefix("kintool · 大小 ") == true)
// Under load an initial title can be copied before the worker gets CPU.
// Pump the main run loop and require an actual result, not just the prefix.
let deadline = Date().addingTimeInterval(3)
while fileMenu.items.first?.title.contains("计算中") == true, Date() < deadline {
    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
}
let actualSize = FileSizeReport.measure(sizedFile)
precondition(actualSize.inaccessible == 0)
precondition(fileMenu.items.first?.title == FileSizeReport.menuTitle(actualSize, count: 1, finished: true))
try? FileManager.default.removeItem(at: sizeFolder)
print("Finder size line passed")
