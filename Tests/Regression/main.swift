import AppKit
import Darwin

let fm = FileManager.default
let scratch = fm.temporaryDirectory.appendingPathComponent("kintool-tests-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: scratch) }

func checkTelemetry() {
    var stats = vm_statistics64()
    stats.active_count = 100
    stats.inactive_count = 20
    stats.speculative_count = 3
    stats.wire_count = 50
    stats.compressor_page_count = 12
    stats.purgeable_count = 2
    stats.external_page_count = 32
    precondition(MemorySnapshot.usedPages(stats) == 151)
    stats.external_page_count = UInt32.max
    precondition(MemorySnapshot.usedPages(stats) == 0)
    precondition([1, 2, 4, 3, nil].map(MemorySnapshot.pressureName) == ["正常", "偏高", "紧张", "未知", "未知"])
    var warning = ThresholdWarning()
    precondition([84, 85, 91, 83, 80, 86, nil, 90].map { warning.update($0, limit: 85, margin: 5) }
        == [false, true, false, false, false, true, false, true])
    let readings = HardwareTemperature.readings([("gas gauge", 32), ("gas gauge 2", 30), ("gas gauge", 0)])
    precondition(readings.chip == nil && readings.battery == 31)
    let chip = HardwareTemperature.select([("PMU tdie3", 47), ("PMU tdie4", 51), ("PMU tdie5", .nan)])
    let memory = MemorySnapshot(used: 150, total: 200, pressure: "正常")
    precondition(MenuTelemetry.allCases.map { $0.text(chip: chip, memory: memory) }
        == ["51°C 内存75%", "51°C", "内存75%", ""])
    precondition(MenuTelemetry.both.text(chip: nil, memory: memory) == "内存75%")
    let start = Date(timeIntervalSinceReferenceDate: 100)
    var history = TelemetryHistory()
    func add(_ seconds: Int, valid: Bool = true) {
        let value = SystemReading(date: start.addingTimeInterval(Double(seconds)), battery: nil,
                                  memory: memory, thermal: .init(state: .nominal), chip: valid ? chip : nil)
        history.record(TrendSample(value, interval: .fast))
    }
    add(0)
    add(5)
    add(10, valid: false)
    add(15)
    add(200)
    add(200)
    precondition(TrendMetric.chip.series(history.samples, since: start).map(\.segment) == [1, 1, 2, 3])
    precondition(TrendMetric.memory.series(history.samples, since: start).map(\.segment) == [1, 1, 1, 1, 2])
    precondition(TrendMetric.power.series(history.samples, since: start).isEmpty)
    for tick in 41...820 { add(tick * 5) }
    precondition(history.samples.count == 721)
    add(30)
    precondition(history.samples.count == 1)
    print("Telemetry: VM accounting, pressure, alerts, sensor fallback, graph gaps and retention passed")
}

func checkClipboard() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func entry(_ text: String) -> ClipboardHistory.Entry {
        board.clearContents()
        precondition(board.setString(text, forType: .string))
        return ClipboardHistory.Entry(board: board)!
    }
    var policy = ClipboardRecordingPolicy()
    policy.excludedIDs = ["app.private"]
    precondition(policy.activated("app.private") && policy.isExcluded("app.private"))
    precondition(policy.activated("app.public") && !policy.isExcluded("app.public"))
    precondition(!policy.activated("app.public"))
    let marked = NSPasteboardItem()
    marked.setString("test", forType: .string)
    marked.setString("app.private", forType: .init("org.nspasteboard.source"))
    board.clearContents()
    precondition(board.writeObjects([marked]))
    precondition(ClipboardHistory.Entry(board: board, excludedApps: policy.excludedIDs) == nil)
    let image = NSPasteboardItem()
    image.setData(Data([2, 4, 6]), forType: .png)
    board.clearContents()
    precondition(board.writeObjects([image]))
    precondition(ClipboardHistory.Entry(board: board, includeImages: false) == nil)
    precondition(ClipboardHistory.Entry(board: board)?.kind == "图片")
    let file = scratch.appendingPathComponent("history.plist")
    let pin = entry("hello world")
    let group = entry("分组")
    let queue = entry("队列")
    var history = ClipboardHistory()
    history.record(pin)
    try history.save(to: file)
    let legacy = try ClipboardHistory.load(from: file)
    precondition(!legacy.entries[0].isPinned)
    history.togglePin(pin.id)
    history.record(group)
    history.setGroup("实验室", for: group.id)
    history.record(queue, collecting: true)
    for index in 0..<48 { history.record(entry("普通 \(index)")) }
    precondition(history.displayEntries.first?.id == pin.id && history.entries.count == 40)
    precondition(history.ordinaryCount == 37)
    precondition(history.entry(group.id)?.matches("实验 分组") == true && history.entry(pin.id)?.matches("hello 置顶") == true)
    history.removeOrdinary()
    precondition(Set(history.entries.map(\.id)) == [pin.id, group.id, queue.id])
    precondition(history.stack == [queue.id])
    var full = ClipboardHistory()
    for n in 0..<40 {
        let snippet = entry("pinned \(n)")
        precondition(full.record(snippet))
        full.togglePin(snippet.id)
    }
    let before = full.entries.map(\.id)
    precondition(!full.record(entry("overflow"), collecting: true))
    precondition(full.entries.map(\.id) == before && full.stack.isEmpty)
    full.togglePin(before[0])
    precondition(full.record(entry("replacement")) && full.entry(before[0]) == nil)
    let long = entry(String(repeating: "a", count: 530_000) + " needle 示例")
    precondition(long.searchBytes > 512 * 1024 && long.matches("示例 NEEDLE") && !long.matches("no.example"))
    let persistence = ClipboardPersistence(file: file)
    for _ in 0..<20 { persistence.stage(history) { preconditionFailure() } }
    try persistence.saveNow(ClipboardHistory())
    persistence.flush()
    let cleared = try ClipboardHistory.load(from: file)
    precondition(cleared.entries.isEmpty && cleared.stack.isEmpty)
    persistence.stage(history) { preconditionFailure() }
    persistence.flush()
    let restored = try ClipboardHistory.load(from: file)
    precondition(restored.entry(pin.id)?.isPinned == true && restored.entry(group.id)?.group == "实验室")
    let attrs = try fm.attributesOfItem(atPath: file.path)
    precondition(attrs[.posixPermissions] as? Int == 0o600)
    print("Clipboard: private source, image filter, pins, grouping, eviction and ordered saves passed")
}

checkTelemetry()
try checkClipboard()

func checkMedia() throws {
    let suite = "kintool.tests.\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let output = scratch.appendingPathComponent("媒体 Output", isDirectory: true)
    try fm.createDirectory(at: output, withIntermediateDirectories: false)
    let source = scratch.appendingPathComponent("test.png")
    try Data([1, 2, 3]).write(to: source)
    let time = Date(timeIntervalSince1970: 12000)
    let first = try MediaDestination.publishScreenshot(source, in: output, at: time)
    try Data([4, 5]).write(to: source)
    let second = try MediaDestination.publishScreenshot(source, in: output, at: time)
    let firstBytes = try Data(contentsOf: first)
    let secondBytes = try Data(contentsOf: second)
    precondition(first != second && firstBytes == Data([1, 2, 3]) && secondBytes == Data([4, 5]))
    for kind in MediaDestination.allCases {
        try kind.choose(output, in: preferences)
        let current = try kind.directory(in: preferences)
        precondition(current == output.standardizedFileURL)
    }
    try fm.removeItem(at: output)
    for kind in MediaDestination.allCases {
        do {
            _ = try kind.directory(in: preferences)
            preconditionFailure("Recreated a missing custom directory")
        } catch { precondition(!fm.fileExists(atPath: output.path)) }
        try kind.choose(nil, in: preferences)
        precondition(kind.customFolder(in: preferences) == nil)
    }
    print("Media: paths, matching timestamps, no overwrites and missing volumes passed")
}
try checkMedia()
