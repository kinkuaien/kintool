import AppKit
import AVFoundation
import Carbon
import CoreText
import ImageIO
let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--ocr-file" {
    do {
        let file = URL(fileURLWithPath: arguments[2])
        let image = try ScreenshotImage.read(CGImageSourceCreateWithURL(file as CFURL, nil))
        let text = try ScreenshotImage.recognizeWithVision(image)
        FileHandle.standardOutput.write(Data(text.utf8))
    } catch {
        exit(1)
    }
} else if arguments.contains("--self-test") {
    precondition(Set(SettingsTopic.all.map(\.id)).count == SettingsTopic.all.count)
    for topic in SettingsTopic.all {
        precondition(SettingsTopic.search(topic.title).contains { $0.id == topic.id })
    }
    precondition(SettingsTopic.search("dockside").first?.title == "文件暂存架")
    precondition(SettingsTopic.search("录屏 快捷键").first?.title == "截图与录屏快捷键")
    precondition(SettingsTopic.search("纯文本 粘贴").first?.title == "剪贴板历史")
    precondition(SettingsTopic.search("内存 占用").first?.title == "状态与充电设置")
    precondition(SettingsTopic.search("  ").isEmpty)
    for (query, first) in [("文件夹大小", "访达扩展"), ("右键大小", "访达扩展"),
                            ("录屏保存位置", "保存位置"), ("截图快捷键", "截图与录屏快捷键"),
                            ("内存占用", "状态与充电设置"), ("ＷＩＮ 键位映射", "Windows 键盘修饰键"),
                            ("ｉＣｏｐｙ 置顶", "剪贴板隐私与清理"), ("录屏权限", "隐私与扩展")] {
        precondition(SettingsTopic.search(query).first?.title == first, "Search mismatch: " + query)
    }
    let memory = MemorySnapshot(used: 8_000_000_000, total: 16_000_000_000, pressure: "正常")
    precondition(memory.percent == 50 && memory.label.contains("GB"))
    precondition(ThermalSnapshot(state: .serious).title == "偏高")
    let chip = HardwareTemperature.select([
        ("PMU tdie6", 45.4), ("PMU2 tdie1", 36), ("PMU tdev1", -22),
        ("gas gauge battery", 25.5), ("PMU tcal", 51.8),
    ])
    precondition(chip?.sensor == "PMU tdie6" && chip?.hotspot == 45.4 && chip?.battery == 25.5)
    precondition(HardwareTemperature.select([("PMU tcal", 51.8)]) == nil)
    print("Settings search, aliases and topic IDs passed")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let sizeFolder = folder.appendingPathComponent("大小测试", isDirectory: true)
    try FileManager.default.createDirectory(at: sizeFolder, withIntermediateDirectories: false)
    try Data(repeating: 65, count: 4096).write(to: sizeFolder.appendingPathComponent("样本.txt"))
    let measured = FileSizeReport.measure(sizeFolder)
    precondition(measured.files == 1 && measured.folders >= 1 && measured.logical >= 4096 && !measured.cancelled)
    precondition(FileSizeReport.grouped(1_234_567) == "1,234,567")
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try FileActions.createTextFile(in: folder)
    try Data("original".utf8).write(to: first)
    let second = try FileActions.createTextFile(in: folder)
    let original = try Data(contentsOf: first)
    precondition(original == Data("original".utf8) && first != second)
    let parent = try FileActions.containingFolder(for: first)
    precondition(parent.path == folder.path)

    let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 2, wheel2: 3, wheel3: 0)!
    transformScroll(wheel, by: -2)
    precondition(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -4)
    precondition(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 3)
    let trackpad = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0)!
    let before = trackpad.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    transformScroll(trackpad, by: -3)
    precondition(trackpad.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == before)
    for format in ["zip", "7z"] {
        let archive = folder.appendingPathComponent("归档." + format)
        let extracted = folder.appendingPathComponent("解压-" + format)
        try ClipboardArchiveTools.createArchive(from: [first, second], at: archive, format: format)
        let listing = try ArchiveExtraction.listContents(of: archive)
        precondition(listing.contains(first.lastPathComponent) && listing.contains(second.lastPathComponent))
        try ArchiveExtraction.extract(archive, to: extracted)
        let restored = try Data(contentsOf: extracted.appendingPathComponent(first.lastPathComponent))
        precondition(restored == original)
        precondition(FileManager.default.fileExists(atPath: extracted.appendingPathComponent(second.lastPathComponent).path))
    }
    let encrypted = folder.appendingPathComponent("加密归档.zip")
    let restoredEncrypted = folder.appendingPathComponent("AES 解压")
    let wrongPassword = folder.appendingPathComponent("密码错误")
    let testPassword = "kintool 自检 42"
    try ClipboardArchiveTools.createArchive(from: [first, second], at: encrypted, format: "zip", password: testPassword)
    let visibleNames = try ArchiveExtraction.listContents(of: encrypted)
    precondition(visibleNames.contains(first.lastPathComponent))
    do {
        try ArchiveExtraction.extract(encrypted, to: wrongPassword, password: "incorrect")
        preconditionFailure("An encrypted ZIP accepted the wrong password")
    } catch {
        precondition(!FileManager.default.fileExists(atPath: wrongPassword.path))
    }
    try ArchiveExtraction.extract(encrypted, to: restoredEncrypted, password: testPassword)
    let decrypted = try Data(contentsOf: restoredEncrypted.appendingPathComponent(first.lastPathComponent))
    precondition(decrypted == original)
    let emptyDirectory = folder.appendingPathComponent("空目录", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyDirectory, withIntermediateDirectories: false)
    let emptyZIP = folder.appendingPathComponent("空目录.zip")
    do {
        try ClipboardArchiveTools.createArchive(from: [emptyDirectory], at: emptyZIP, format: "zip", password: testPassword)
        preconditionFailure("Expected an empty encrypted archive to be rejected")
    } catch EncryptedZIP.Failure.emptyArchive {
        precondition(!FileManager.default.fileExists(atPath: emptyZIP.path))
    }
    print("AES-256 ZIP round trip and incorrect-password cleanup passed")

    let shelfStorage = ShelfStorage(directory: folder.appendingPathComponent("Shelf"))
    let legacyFiles = try PropertyListEncoder().encode([ShelfFile(first), ShelfFile(second)])
    var shelf = try shelfStorage.load(legacyData: legacyFiles)
    let defaultSection = shelf.sections[0].id
    precondition(shelf.sections[0].entries.compactMap(shelfStorage.url(for:)).map(\.path) == [first.path, second.path])

    let section = shelf.addSection(named: "工作")
    let shelfSource = folder.appendingPathComponent("暂存副本.txt")
    try Data("independent copy".utf8).write(to: shelfSource)
    let copy = try shelfStorage.makeCopy(of: shelfSource)
    let duplicateName = try shelfStorage.makeCopy(of: shelfSource)
    shelf.add([copy, duplicateName], to: section)
    shelf.move([duplicateName.id], from: section, to: defaultSection)
    shelf.renameSection(section, to: "项目")
    try shelfStorage.save(shelf)
    try FileManager.default.moveItem(at: shelfSource, to: folder.appendingPathComponent("已移走.txt"))
    let restoredShelf = try shelfStorage.load(legacyData: nil)
    precondition(restoredShelf.sections.map(\.name) == ["默认分区", "项目"])
    for entry in [restoredShelf.sections[0].entries[2], restoredShelf.sections[1].entries[0]] {
        guard let stored = shelfStorage.url(for: entry) else { preconditionFailure("Missing saved copy URL") }
        let bytes = try Data(contentsOf: stored)
        precondition(bytes == Data("independent copy".utf8) && stored.lastPathComponent == "暂存副本.txt")
    }
    var merged = restoredShelf
    merged.removeSection(section)
    precondition(merged.sections.count == 1 && merged.sections[0].entries.count == 4)
    print("Shelf migration, sections and independent copies passed")

    let mainDisplay = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let leftDisplay = CGRect(x: -1280, y: 180, width: 1280, height: 900)
    let displays = [mainDisplay, leftDisplay]
    let spanningWindow = CGRect(x: -500, y: 250, width: 700, height: 400)
    precondition(DimmingDisplayMode.focusedDisplay(for: spanningWindow, among: displays) == 1)
    precondition(DimmingDisplayMode.focusedDisplay(for: mainDisplay, among: displays) == 0)
    precondition(DimmingDisplayMode.focusedDisplay(for: .zero, among: displays) == nil)
    precondition(DimmingDisplayMode.coversScreen(mainDisplay, mainDisplay))
    precondition(!DimmingDisplayMode.coversScreen(spanningWindow, leftDisplay))

    let baseline: [UInt64: UInt64] = [0x700000004: 0x700000005]
    let swap = KeyboardMapping.plan(KeyboardMapping.swapped, over: baseline)
    precondition(swap[KeyboardModifier.option.usage] == KeyboardModifier.command.usage)
    precondition(swap[KeyboardModifier.rightCommand.usage] == KeyboardModifier.rightOption.usage)
    precondition(swap[KeyboardModifier.control.usage] == nil && swap[0x700000004] == 0x700000005)
    precondition(KeyboardMapping.plan([.control: .capsLock], over: swap)[KeyboardModifier.control.usage]
                 == KeyboardModifier.capsLock.usage)
    precondition(KeyboardMapping.plan([:], over: baseline) == baseline)
    let keyboardA = KeyboardIdentity(transport: "Bluetooth Low Energy", vendor: 5, product: 10, serial: "A123")!
    let keyboardB = KeyboardIdentity(transport: "Bluetooth Low Energy", vendor: 5, product: 10, serial: "B456")!
    precondition(keyboardA != keyboardB)
    precondition(KeyboardIdentity(transport: "USB", vendor: 5, product: 10, serial: nil) == nil)
    precondition(KeyboardIdentity(transport: "USB", vendor: 5, product: 10, serial: "00-00") == nil)
    let bluetoothID = "12345678-1234-1234-1234-123456789012"
    let bluetoothKeyboard = KeyboardIdentity(transport: "Bluetooth Low Energy", vendor: 5, product: 10,
                                             serial: "Serial Number", physicalID: bluetoothID)
    precondition(bluetoothKeyboard != nil)
    precondition(KeyboardIdentity(transport: "USB", vendor: 5, product: 10,
                                  serial: "Serial Number", physicalID: bluetoothID) == nil)
    let savedKeyboard = try PropertyListEncoder().encode(keyboardA)
    let recoveredKeyboard = try PropertyListDecoder().decode(KeyboardIdentity.self, from: savedKeyboard)
    precondition(recoveredKeyboard == keyboardA)
    precondition(!KeyboardMapping.conflicts(KeyboardMapping.swapped, with: baseline))
    precondition(!KeyboardMapping.conflicts(KeyboardMapping.swapped, with: swap))
    precondition(KeyboardMapping.conflicts(KeyboardMapping.swapped, with: [
        KeyboardModifier.option.usage: KeyboardModifier.control.usage,
    ]))
    let inputRules = [AppInputRule(id: "org.example.editor", appName: "Editor", sourceID: "com.apple.keylayout.ABC")]
    let encodedRules = try PropertyListEncoder().encode(inputRules)
    let recoveredRules = try PropertyListDecoder().decode([AppInputRule].self, from: encodedRules)
    precondition(recoveredRules == inputRules)
    print("External keyboard identity, mapping conflicts and app input source preferences passed")
    let visible = CGRect(x: -1000, y: 24, width: 900, height: 600)
    precondition(visible.contains(ShelfDockEdge.bottom.dropTargetFrame(in: visible)))
    precondition(ShelfDockEdge.left.dropTargetFrame(in: visible).minX == visible.minX + 4)
    precondition(ShelfDockEdge.right.dropTargetFrame(in: visible).maxX == visible.maxX - 4)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==")!
    let rtf = Data(#"{\rtf1 Sample}"#.utf8)
    item.setData(png, forType: .png)
    item.setData(rtf, forType: .rtf)
    item.setString("测试", forType: .string)
    precondition(board.writeObjects([item]))
    let entry = ClipboardHistory.Entry(board: board)!
    var history = ClipboardHistory()
    history.record(entry, collecting: true)
    history.setGroup("测试分组", for: entry.id)
    let historyFile = folder.appendingPathComponent("Clipboard.plist")
    try history.save(to: historyFile)
    let restoredHistory = try ClipboardHistory.load(from: historyFile)
    let restoredEntry = restoredHistory.entry(entry.id)!
    precondition(restoredHistory.stack == [entry.id] && restoredEntry.group == "测试分组")
    precondition(restoredEntry.matches(" 测试分组 ") && restoredEntry.matches("文本"))
    precondition(!restoredEntry.matches("没有匹配的文字"))
    let longItem = NSPasteboardItem()
    longItem.setString(String(repeating: "a", count: 100) + "Search Tail", forType: .string)
    board.clearContents()
    precondition(board.writeObjects([longItem]))
    precondition(ClipboardHistory.Entry(board: board)!.matches("search tail"))
    let restoredMenuOrder = MenuSection.order(restoring: ["clipboard", "unknown", "clipboard", "system"])
    precondition(Array(restoredMenuOrder.prefix(2)) == [.clipboard, .system])
    precondition(restoredMenuOrder.count == MenuSection.allCases.count
                 && Set(restoredMenuOrder) == Set(MenuSection.allCases))
    let restoredItem = restoredEntry.pasteboardItem()
    precondition(restoredItem.data(forType: .png) == png)
    precondition(restoredItem.data(forType: .rtf) == rtf)
    precondition(restoredItem.string(forType: .string) == "测试")
    board.clearContents()
    precondition(board.writeObjects([restoredItem]))
    precondition(ClipboardHistory.Entry(board: board) == nil)
    let concealed = NSPasteboardItem()
    concealed.setString("sensitive", forType: .string)
    concealed.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    board.clearContents()
    precondition(board.writeObjects([concealed]))
    precondition(ClipboardHistory.Entry(board: board) == nil)
    let plainTextBoard = PlainTextPasteboard(board)
    let sourceText = plainTextBoard.readText()!
    precondition(sourceText.text == "sensitive")
    precondition(plainTextBoard.putTemporaryText("第一段\n第二段", ifUnchanged: sourceText.change))
    precondition(board.string(forType: .string) == "第一段\n第二段")
    let repeatedSource = plainTextBoard.readText()!
    precondition(repeatedSource.text == sourceText.text)
    precondition(plainTextBoard.putTemporaryText("重复粘贴", ifUnchanged: repeatedSource.change))
    precondition(plainTextBoard.restore() && board.string(forType: .string) == "sensitive")
    precondition(ClipboardHistory.Entry(board: board) == nil)
    board.clearContents()
    let rtfOnly = NSPasteboardItem()
    rtfOnly.setData(Data(#"{\rtf1\ansi {\b Sample}\par Next}"#.utf8), forType: .rtf)
    precondition(board.writeObjects([rtfOnly]))
    let originalRTF = board.data(forType: .rtf)!
    let rtfSource = plainTextBoard.readText()!
    precondition(rtfSource.text == "Sample\nNext")
    precondition(ClipboardHistory.Entry(board: board)?.plainTextForPaste == rtfSource.text)
    precondition(plainTextBoard.putTemporaryText(rtfSource.text, ifUnchanged: rtfSource.change))
    precondition(board.data(forType: .rtf) == nil)
    precondition(plainTextBoard.restore() && board.data(forType: .rtf) == originalRTF)
    let current = plainTextBoard.readText()!
    precondition(plainTextBoard.putTemporaryText("旧文字", ifUnchanged: current.change))
    board.clearContents()
    precondition(board.setString("用户新复制的文字", forType: .string))
    precondition(!plainTextBoard.putTemporaryText(current.text, ifUnchanged: current.change))
    precondition(!plainTextBoard.restore() && board.string(forType: .string) == "用户新复制的文字")
    print("Plain-text paste preserves original formats and newer clipboard changes")
    try checkImageConversion(in: folder, png: png)
    try checkFileOperations(in: folder, source: first, other: second, expected: original)
    try checkFinderBatchTools(in: folder)
    try checkUninstallHistory()
    try checkAppLeftovers(in: folder)
    try checkBatteryTools(in: folder)
    for (json, expected): (String, FocusStatus) in [
        (#"{"data":[{}]}"#, .inactive),
        (#"{"data":[{"storeAssertionRecords":[]}]}"#, .inactive),
        (#"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.donotdisturb.mode.default"}}]}]}"#, .doNotDisturb),
        (#"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.work"}}]}]}"#, .otherFocus),
        (#"{"data":[{"storeAssertionRecords":null},{}]}"#, .unavailable),
        (#"{"data":[{"storeAssertionRecords":[{}]}]}"#, .unavailable),
    ] {
        precondition(FocusStatus.decode(Data(json.utf8)) == expected)
    }
    let profiles = EnergyProfile.parse("Battery Power:\n lowpowermode 1\nAC Power:\n powermode 2\n")
    precondition(profiles.map(\.mode) == [.low, .high])
    precondition(profiles[0].command(for: .high) == nil)
    precondition(profiles[0].command(for: .automatic) == "/usr/bin/pmset -b lowpowermode 0")
    precondition(profiles[1].command(for: .high) == "/usr/bin/pmset -c powermode 2")
    let screenSize = CGSize(width: 1_440, height: 900)
    let savedRegion = CaptureRegion(displayUUID: "test-display", displaySize: screenSize,
                                    from: CGPoint(x: 160.3, y: 130), to: CGPoint(x: -8, y: 30.2))!
    let regionData = try PropertyListEncoder().encode(savedRegion)
    let resumedRegion = try PropertyListDecoder().decode(CaptureRegion.self, from: regionData)
    precondition(resumedRegion.displayUUID == "test-display")
    precondition(resumedRegion.rect == CGRect(x: 0, y: 30, width: 161, height: 100))
    precondition(resumedRegion.screenRect(displayOrigin: CGPoint(x: -1_440, y: -180), currentSize: screenSize)
                 == CGRect(x: -1_440, y: -150, width: 161, height: 100))
    precondition(resumedRegion.screenRect(displayOrigin: .zero, currentSize: CGSize(width: 1_920, height: 1_080)) == nil)
    precondition(CaptureRegion(displayUUID: "test-display", displaySize: screenSize, from: .zero, to: .zero) == nil)
    if #available(macOS 15.0, *) {
        precondition(ScreenRecording.regionConfiguration(resumedRegion.rect, displaySize: screenSize) == resumedRegion.rect)
        precondition(ScreenRecording.regionConfiguration(CGRect(x: -5, y: 30, width: 120, height: 90), displaySize: screenSize) == nil)
        let crop = ScreenRecording.dimensions(rect: resumedRegion.rect, scale: 2)
        precondition(crop?.width == 322 && crop?.height == 200)
        let dimensions = ScreenRecording.dimensions(rect: CGRect(x: 0, y: 0, width: 3_499, height: 2_000), scale: 2)
        precondition(dimensions?.width == 3_840 && dimensions?.height.isMultiple(of: 2) == true)
        precondition(ScreenRecording.dimensions(rect: .zero, scale: 1) == nil)
    }
    try checkFixedAndPointedScreenshots()
    try checkScreenshotTools(in: folder)
    try checkScrollingScreenshot()
    try MainActor.assumeIsolated {
        let firstRecording = AudioRecording.outputURL(in: folder)
        let secondRecording = AudioRecording.outputURL(in: folder)
        precondition(firstRecording.pathExtension == "m4a" && firstRecording != secondRecording)
        do {
            let output = try AVAudioFile(forWriting: firstRecording, settings: AudioRecording.encodingSettings)
            let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 4_096)!
            buffer.frameLength = 4_096
            let channel = buffer.floatChannelData![0]
            for index in 0..<Int(buffer.frameLength) { channel[index] = 0 }
            try output.write(from: buffer)
        }
        let reopenedAudio = try AVAudioFile(forReading: firstRecording)
        precondition(reopenedAudio.fileFormat.channelCount == 1 && reopenedAudio.length > 0)
        checkQuickSwitches()
        checkMenuShortcuts()
    }
    print("Self-test passed (file operations, image conversion, wheel, archives, clipboard, shelf, uninstall preview and battery)")
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = Toolkit()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}


private func checkFinderBatchTools(in root: URL) throws {
    let manager = FileManager.default
    let sources = root.appendingPathComponent("整理来源")
    let output = root.appendingPathComponent("整理输出")
    try manager.createDirectory(at: sources, withIntermediateDirectories: false)
    try manager.createDirectory(at: output, withIntermediateDirectories: false)
    let note = sources.appendingPathComponent("会议记录.md")
    let backup = sources.appendingPathComponent("会议记录.txt")
    let noExtension = sources.appendingPathComponent("README")
    let files = [note, backup, noExtension]
    for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }

    let jobs = try ClipboardArchiveTools.batchArchivePlan([note, backup], format: "7z", separate: true,
                                                           date: nil, folder: output)
    precondition(jobs.map { $0.destination.lastPathComponent } == ["会议记录.md.7z", "会议记录.txt.7z"])
    for job in jobs {
        try ClipboardArchiveTools.createArchive(from: job.sources, at: job.destination, format: "7z")
        let listing = try ArchiveExtraction.listContents(of: job.destination)
        precondition(listing.contains(job.sources[0].lastPathComponent))
    }
    let merged = try ClipboardArchiveTools.batchArchivePlan(files, format: "zip", separate: false,
                                                              date: "2026-12-01", folder: output)
    precondition(merged.count == 1 && merged[0].destination.lastPathComponent == "归档 2026-12-01.zip")
    let sameName = output.appendingPathComponent(note.lastPathComponent)
    try Data().write(to: sameName)
    do {
        _ = try ClipboardArchiveTools.batchArchivePlan([note, sameName], format: "zip", separate: true,
                                                        date: nil, folder: root)
        preconditionFailure("Batch accepted colliding archive output paths")
    } catch {
        precondition(manager.fileExists(atPath: note.path) && manager.fileExists(atPath: sameName.path))
    }
    do {
        _ = try ClipboardArchiveTools.batchArchivePlan([sources, note], format: "zip", separate: true,
                                                        date: nil, folder: nil)
        preconditionFailure("Batch accepted an output inside a selected folder")
    } catch {
        precondition(manager.fileExists(atPath: note.path))
    }

    let groups = try FileActions.groupByFileName(files)
    precondition(groups.map { $0.folder.lastPathComponent } == ["会议记录", "README 文件夹"])
    precondition(groups.map { $0.transfers.count } == [2, 1])
    precondition(groups.flatMap(FileActions.moveIntoNamedFolder).isEmpty)
    for item in groups.flatMap(\.transfers) {
        let restored = try Data(contentsOf: item.destination)
        precondition(restored == Data(item.source.lastPathComponent.utf8))
        precondition(!manager.fileExists(atPath: item.source.path))
    }
    try Data("keep".utf8).write(to: note)
    let protected = try FileActions.groupByFileName([note])
    precondition(protected.flatMap(FileActions.moveIntoNamedFolder).count == 1)
    let existing = try Data(contentsOf: note)
    precondition(existing == Data("keep".utf8))
    print("Finder batch archive and file-name folders passed")
}

private func checkUninstallHistory() throws {
    let suite = "local.kinkuaienkin.kintool.uninstall-self-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = AppUninstallHistory(defaults: defaults)
    for index in 0..<101 {
        try history.record(AppUninstallRecord(date: Date(timeIntervalSince1970: Double(index)), name: "Test \(index)",
                                               bundleID: "org.example.fixture", originalPath: "/Applications/Fixture.app",
                                               movedDataItems: 2, skippedDataItems: 1))
    }
    let reopened = try AppUninstallHistory(defaults: defaults).records()
    precondition(reopened.count == 100 && reopened.first?.name == "Test 100" && reopened.last?.name == "Test 1")
    precondition(reopened.first?.movedDataItems == 2 && reopened.first?.skippedDataItems == 1)
}

private func checkFileOperations(in folder: URL, source: URL, other: URL, expected: Data) throws {
    let files = FileManager.default
    let destination = folder.appendingPathComponent("目标")
    try files.createDirectory(at: destination, withIntermediateDirectories: false)
    let copy = FileActions.Transfer(source: source, destination: destination.appendingPathComponent(source.lastPathComponent))
    try FileActions.perform(.copy, on: copy)
    let copiedBytes = try Data(contentsOf: copy.destination)
    precondition(copiedBytes == expected)
    do {
        try FileActions.perform(.copy, on: copy)
        preconditionFailure("Copy overwrote an existing file")
    } catch FileActions.ActionError.fileOperation(let status) {
        precondition(status == EEXIST)
    }
    let nested = FileActions.Transfer(source: destination, destination: destination.appendingPathComponent("后代"))
    do {
        try FileActions.perform(.copy, on: nested)
        preconditionFailure("A folder was copied into itself")
    } catch FileActions.ActionError.descendants {}

    let move = FileActions.Transfer(source: other, destination: destination.appendingPathComponent(other.lastPathComponent))
    try FileActions.perform(.move, on: move)
    precondition(!files.fileExists(atPath: other.path) && files.fileExists(atPath: move.destination.path))
    let rename = try FileActions.renamePlan(for: [move.destination], prefix: "前缀-", suffix: "-副本")
    precondition(rename[0].destination.pathExtension == other.pathExtension)
    try FileActions.validatePlan(rename, for: .rename)
    try FileActions.perform(.rename, on: rename[0])
    precondition(files.fileExists(atPath: rename[0].destination.path))
    precondition(files.fileExists(atPath: source.path))

    let archive = folder.appendingPathComponent("移除测试.zip")
    try ClipboardArchiveTools.createArchive(from: [source], at: archive, format: "zip")
    let conflict = folder.appendingPathComponent("移除测试")
    try files.createDirectory(at: conflict, withIntermediateDirectories: false)
    let sibling = try ArchiveExtraction.siblingDestination(for: archive)
    precondition(sibling.lastPathComponent == "移除测试 2")
    do {
        try ArchiveExtraction.extractAndOptionallyTrash(archive, to: conflict, trashSource: true) { _ in
            preconditionFailure("Trash was called after a failed extraction")
        }
        preconditionFailure("Extraction overwrote the destination")
    } catch {
        precondition(files.fileExists(atPath: archive.path))
    }
    let trashed = folder.appendingPathComponent("废纸篓替身.zip")
    let trashError = try ArchiveExtraction.extractAndOptionallyTrash(archive, to: sibling, trashSource: true) { original in
        precondition(files.fileExists(atPath: sibling.appendingPathComponent(source.lastPathComponent).path))
        try files.moveItem(at: original, to: trashed)
    }
    precondition(trashError == nil && !files.fileExists(atPath: archive.path) && files.fileExists(atPath: trashed.path))
}

private func checkImageConversion(in folder: URL, png: Data) throws {
    let source = folder.appendingPathComponent("转换输入.png")
    let output = folder.appendingPathComponent("转换输出.jpg")
    try png.write(to: source)
    try FileActions.perform(.convert(.jpeg), on: .init(source: source, destination: output))
    let bytes = try Data(contentsOf: output)
    precondition(bytes.prefix(2) == Data([0xff, 0xd8]))
}


private func checkAppLeftovers(in folder: URL) throws {
    let files = FileManager.default
    let library = folder.appendingPathComponent("测试 Library")
    let preferences = library.appendingPathComponent("Preferences")
    let caches = library.appendingPathComponent("Caches")
    try files.createDirectory(at: preferences, withIntermediateDirectories: true)
    try files.createDirectory(at: caches, withIntermediateDirectories: true)
    let id = "test.kintool.fixture"
    let config = preferences.appendingPathComponent(id + ".plist")
    try Data("fixture".utf8).write(to: config)
    try Data().write(to: preferences.appendingPathComponent(id + ".other.plist"))
    let linked = caches.appendingPathComponent(id)
    try files.createSymbolicLink(at: linked, withDestinationURL: folder)
    let scan = AppLeftovers.scan(bundleID: id, library: library)
    precondition(scan.entries.map(\.url.path) == [config.path])
    precondition(scan.unavailable.map(\.path) == [linked.path])
    precondition(scan.entries[0].stillMatches())
    try files.moveItem(at: config, to: preferences.appendingPathComponent("original.plist"))
    try Data().write(to: config)
    precondition(!scan.entries[0].stillMatches())
    precondition(AppLeftovers.scan(bundleID: "../outside", library: library).entries.isEmpty)
}

private func checkBatteryTools(in folder: URL) throws {
    precondition(BatteryTelemetry.degrees(3512) == 35.12)
    precondition(BatteryTelemetry.power(voltage: 4_000, amperage: 6_000) == 24)
    precondition(BatteryTelemetry.power(voltage: 4_000, amperage: NSNumber(value: UInt64.max - 999)) == -4)
    precondition(BatteryTelemetry.degrees(0) == nil && BatteryTelemetry.degrees(12_000) == nil)
    precondition(ChargeLimitShortcut.parse(" 91.0 %\n") == 91)
    precondition(ChargeLimitShortcut.parse("35") == nil && ChargeLimitShortcut.parse("91.5") == nil)
    let mock = folder.appendingPathComponent("test-shortcuts")
    let script = #"""
    #!/bin/sh
    set -eu
    test "$1" = run
    test "$2" = "kintool fixture"
    test "$3" = --input-path
    test "$(cat "$4")" = 91
    test "$5" = --output-path
    test "$7" = --output-type
    test "$8" = public.plain-text
    printf '90%%\n' > "$6"
    """#
    try Data(script.utf8).write(to: mock)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mock.path)
    let effective = try ChargeLimitShortcut.run(name: "kintool fixture", limit: 91, executable: mock)
    precondition(effective == 90)
    if let status = BatteryTelemetry.read() {
        let temperature = status.temperature.map { String(format: "%.2f°C", $0) } ?? "unavailable"
        print("Power telemetry: \(status.percent ?? -1)%, temperature \(temperature), AC=\(status.onPower)")
    }
}


@MainActor
private func checkQuickSwitches() {
    _ = NSApplication.shared
    let kit = Toolkit()
    defer { kit.systemTools.power.stop() }
    let previous = NSApp.mainMenu
    kit.installApplicationMenu()
    let keys = NSApp.mainMenu?.items.flatMap { $0.submenu?.items.map(\.keyEquivalent) ?? [] } ?? []
    precondition(["w", "a", "c", "v", ",", "q"].allSatisfy(keys.contains))
    NSApp.mainMenu = previous

    let system = NSMenu()
    kit.systemTools.populate(system)
    let switches = kit.systemTools.quickSwitches
    let menu = system.items[0].submenu!
    let power = system.items[1].submenu!
    precondition(menu.items.isEmpty && power.items.isEmpty)
    power.delegate?.menuNeedsUpdate?(power)
    precondition(power.items.contains { $0.title == "菜单栏监测" })
    let clipboard = NSMenu()
    kit.clipboardArchives.populate(clipboard)
    let history = clipboard.items.first!.submenu!
    precondition(history.items.isEmpty)
    history.delegate?.menuNeedsUpdate?(history)
    precondition(history.items.first?.title == "打开剪贴板历史…")
    let count = history.numberOfItems
    history.delegate?.menuNeedsUpdate?(history)
    precondition(count == history.numberOfItems)
    print("Application keys and lazy clipboard, power and switch menus passed")
    func refresh() {
        menu.delegate?.menuNeedsUpdate?(menu)
    }
    refresh()
    precondition(menu.numberOfItems > 10 && menu.items.prefix(2).allSatisfy { $0.state == .off })
    menu.performActionForItem(at: 0)
    menu.performActionForItem(at: 1)
    refresh()
    precondition(menu.items.prefix(2).allSatisfy { $0.state == .on })
    precondition(menu.items.contains { $0.title == "切换显示分辨率…" })
    switches.setSystemAwake(false)
    switches.timedAwake(30)
    precondition(switches.systemAwake)
    switches.setSystemAwake(false)
    precondition(!switches.systemAwake)
    switches.stop()
    refresh()
    precondition(menu.items.prefix(2).allSatisfy { $0.state == .off })
}


@MainActor
private func checkMenuShortcuts() {
    let suite = "org.kintool.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let manager = ShortcutCenter(defaults: defaults)
    defer { manager.stop() }
    precondition(manager.binding.label == "⌃⌥⇧1" && !manager.enabled)
    let modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    let initial = MenuShortcut(keyCode: UInt32(kVK_F18), modifiers: modifiers, keyName: "F18")
    let updated = MenuShortcut(keyCode: UInt32(kVK_F19), modifiers: modifiers, keyName: "F19")
    let invalid = MenuShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: 0, keyName: "A")
    precondition(!manager.updateBinding(invalid))
    precondition(manager.updateBinding(initial) && !manager.enabled)
    manager.restore {}
    manager.setEnabled(true)
    precondition(manager.enabled && manager.binding == initial)
    precondition(manager.updateBinding(updated) && manager.enabled && manager.binding == updated)

    var conflict: EventHotKeyRef?
    let occupied = MenuShortcut(keyCode: UInt32(kVK_F20), modifiers: modifiers, keyName: "F20")
    let result = RegisterEventHotKey(occupied.keyCode, occupied.modifiers, EventHotKeyID(signature: 12345, id: 1),
                                     GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &conflict)
    if result == noErr, let conflict {
        defer { UnregisterEventHotKey(conflict) }
        precondition(!manager.updateBinding(occupied) && !manager.errorMessage.isEmpty)
        precondition(manager.enabled && manager.binding == updated)
    }
    manager.stop()
    let restored = ShortcutCenter(defaults: defaults)
    restored.restore {}
    precondition(restored.enabled && restored.binding == updated)
    restored.setEnabled(false)
    precondition(!restored.enabled)
}


private func checkFixedAndPointedScreenshots() throws {
    let display = CGSize(width: 1_440, height: 900)
    let size = FixedScreenshotSize(width: 480, height: 321)
    precondition(size.rect(centeredAt: CGPoint(x: 720, y: 450), inside: display)
                 == CGRect(x: 480, y: 290, width: 480, height: 321))
    precondition(size.rect(centeredAt: CGPoint(x: 1_440, y: 900), inside: display)
                 == CGRect(x: 960, y: 579, width: 480, height: 321))
    precondition(size.rect(centeredAt: .zero, inside: display)
                 == CGRect(x: 0, y: 0, width: 480, height: 321))
    precondition(size.rect(centeredAt: .zero, inside: CGSize(width: 320, height: 240)) == nil)
    precondition(!FixedScreenshotSize(width: 4, height: 321).isValid)

    let suite = "local.kinkuaienkin.kintool.screenshot-self-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    precondition(FixedScreenshotSize.load(from: defaults) == .standard)
    size.save(to: defaults)
    precondition(FixedScreenshotSize.load(from: defaults) == size)

    func entry(_ id: Int, layer: Int = 0, alpha: Double = 1, x: CGFloat = -480) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: CGRect(x: x, y: -20, width: 600, height: 400).dictionaryRepresentation,
        ]
    }
    let windows = [entry(1, layer: 25), entry(2, alpha: 0), entry(3, x: 300), entry(4), entry(5)]
    precondition(WindowScreenshot.window(at: CGPoint(x: -100, y: 70), from: windows) == 4)
    precondition(WindowScreenshot.window(at: CGPoint(x: 330, y: 70), from: windows) == 3)
    precondition(WindowScreenshot.window(at: CGPoint(x: 1_000, y: 600), from: windows) == nil)
    print("Fixed screenshot size, display edges and topmost window hit testing passed")
}

private func checkScrollingScreenshot() throws {
    let width = 168
    let frameHeight = 180
    let color = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmap = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
    func content(y: Int, x: Int) -> UInt8 {
        let line = y / 13
        if y % 13 < 4 || x < 8 || x > width - 9 { return 250 }
        let column = x / 6
        let block = (column * 9_953 + line * 19_849 + column * line * 199) % 389
        return block < 235 ? 250 : UInt8(32 + block % 67)
    }
    func frame(from start: Int, repeating: Bool = false) -> CGImage {
        var pixels = Data(capacity: width * frameHeight * 4)
        for y in start..<(start + frameHeight) {
            for x in 0..<width {
                let gray = content(y: repeating ? y % 39 : y, x: x)
                pixels.append(contentsOf: [gray, gray, gray, 255])
            }
        }
        return CGImage(width: width, height: frameHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: color, bitmapInfo: bitmap,
                       provider: CGDataProvider(data: pixels as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
    var stitched = ScrollingImage()
    let snapshots: [(Int, ScrollingImage.Progress)] = [
        (0, .firstFrame), (0, .unchanged), (47, .appended), (21, .reversed),
        (791, .unmatched), (47, .unchanged), (109, .appended), (178, .appended),
    ]
    for (position, expected) in snapshots {
        let actual = try stitched.add(frame(from: position))
        precondition(actual == expected, "Position \(position): expected \(expected), got \(actual)")
    }
    let image = try stitched.image()
    precondition(image.height == frameHeight + 178 && stitched.acceptedCount == 4)
    let data = image.dataProvider!.data! as Data
    for row in 0..<image.height {
        for column in 0..<image.width {
            precondition(data[(row * image.width + column) * 4] == content(y: row, x: column))
        }
    }
    var repeated = ScrollingImage()
    _ = try repeated.add(frame(from: 0, repeating: true))
    let ambiguous = try repeated.add(frame(from: 16, repeating: true))
    precondition(ambiguous == .unmatched && repeated.height == frameHeight)
    let display = CGRect(x: -1_280, y: 100, width: 1_280, height: 760)
    let area = CGRect(x: -1_210, y: 280, width: 1_110, height: 470)
    let controls = ScrollingScreenshot.controlsFrame(outside: area, in: [display])
    precondition(controls.map { display.contains($0) && !area.intersects($0) } == true)
    precondition(ScrollingScreenshot.controlsFrame(outside: display, in: [display]) == nil)
    print("Scrolling screenshot: stable, forward, reverse, gap, repeated content and exact pixel order passed")
}

private func checkScreenshotTools(in folder: URL) throws {
    let context = CGContext(data: nil, width: 780, height: 170, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 780, height: 170))
    let label = NSAttributedString(string: "Kintool Archive 2468", attributes: [
        .font: CTFontCreateWithName("Helvetica-Bold" as CFString, 55, nil),
        .foregroundColor: CGColor(gray: 0, alpha: 1),
    ])
    let line = CTLineCreateWithAttributedString(label)
    context.textPosition = CGPoint(x: 27, y: 57)
    CTLineDraw(line, context)
    let png = try ScreenshotImage.png(context.makeImage()!)
    let decoded = try ScreenshotImage.read(CGImageSourceCreateWithData(png as CFData, nil))
    let recognized = try ScreenshotImage.recognize(decoded)
    precondition(recognized.contains("2468") && recognized.lowercased().contains("kintool"), recognized)
    let pinFolder = folder.appendingPathComponent("贴图区")
    let store = PinStore(directory: pinFolder)
    let file = try store.add(png)
    let reopened = try PinStore(directory: pinFolder).list()
    precondition(reopened.map(\.lastPathComponent) == [file.lastPathComponent])
    let restored = try ScreenshotImage.read(CGImageSourceCreateWithURL(reopened[0] as CFURL, nil))
    precondition(restored.width == 780 && restored.height == 170)

    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    let source = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                           space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (color, area) in [(red, CGRect(x: 0, y: 40, width: 120, height: 40)),
                          (blue, CGRect(x: 0, y: 0, width: 120, height: 40))] {
        source.setFillColor(color)
        source.fill(area)
    }
    let original = source.makeImage()!
    precondition(ScreenshotAnnotation.hex(at: CGPoint(x: 10, y: 75), in: original) == "#FF0000")
    precondition(ScreenshotAnnotation.hex(at: CGPoint(x: 10, y: 5), in: original) == "#0000FF")
    precondition(ScreenshotAnnotation.hex(at: CGPoint(x: 120, y: 5), in: original) == nil)
    let marks = [
        ScreenshotMark(tool: .rectangle, points: [.init(x: 12, y: 15), .init(x: 35, y: 30)], color: green, width: 4),
        ScreenshotMark(tool: .arrow, points: [.init(x: 54, y: 15), .init(x: 105, y: 15)], color: green, width: 4),
        ScreenshotMark(tool: .pen, points: [.init(x: 92, y: 58)], color: green, width: 4),
        ScreenshotMark(tool: .text, points: [.init(x: 15, y: 78)], color: green, width: 4, text: "字 ABC"),
    ]
    let rendered = ScreenshotAnnotation.render(original, marks: marks)!
    let exported = try ScreenshotImage.png(rendered)
    let roundtrip = try ScreenshotImage.read(CGImageSourceCreateWithData(exported as CFData, nil))
    precondition(roundtrip.width == 120 && roundtrip.height == 80)
    for point in [CGPoint(x: 12, y: 23), CGPoint(x: 85, y: 15), CGPoint(x: 92, y: 58)] {
        precondition(ScreenshotAnnotation.hex(at: point, in: roundtrip) == "#00FF00")
    }
    precondition((50..<78).contains { y in
        (15..<84).contains { x in ScreenshotAnnotation.hex(at: CGPoint(x: x, y: y), in: roundtrip) == "#00FF00" }
    })
    print("Screenshot annotation, sRGB color sampling and original-resolution PNG passed")

    let selected = [folder.appendingPathComponent("一.txt"), folder.appendingPathComponent("二.txt")]
    let separate = ClipboardArchiveTools.quickArchivePlan(selected, format: "zip", separate: true, date: "2026-11-28")
    precondition(separate?.map(\.destination.lastPathComponent) == ["一.txt 2026-11-28.zip", "二.txt 2026-11-28.zip"])
    let grouped = ClipboardArchiveTools.quickArchivePlan(selected, format: "7z", separate: false, date: "2026-11-28")
    precondition(grouped?.first?.sources == selected && grouped?.first?.destination.lastPathComponent == "归档 2026-11-28.7z")
    print("OCR, persistent pin and quick archive plan passed")
}
