import Foundation

struct MeasuredSize: Equatable {
    var logical: Int64 = 0
    var allocated: Int64 = 0
    var files = 0
    var folders = 0
    var inaccessible = 0
    var cancelled = false

    mutating func add(_ other: MeasuredSize) {
        logical += other.logical
        allocated += other.allocated
        files += other.files
        folders += other.folders
        inaccessible += other.inaccessible
        cancelled = cancelled || other.cancelled
    }
}

enum FileSizeReport {
    private struct CacheEntry {
        var measured: MeasuredSize
        var modified: Date?
        var stored = Date()
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: CacheEntry] = [:]

    static func formatted(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.includesUnit = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func grouped(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func needsWalk(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    static func menuTitle(_ measured: MeasuredSize, count: Int, finished: Bool) -> String {
        if !finished && measured.files == 0 && measured.folders == 0 && measured.logical == 0 && !measured.cancelled {
            return "kintool · 大小 计算中…"
        }
        if finished && measured.logical == 0 && measured.files == 0 && measured.folders == 0 && measured.inaccessible > 0 {
            return "kintool · 大小 无法读取"
        }
        var title = "kintool · 大小 \(formatted(measured.logical))"
        if finished && measured.allocated > measured.logical + 65_536 {
            title += " · 磁盘 \(formatted(measured.allocated))"
        }
        if measured.inaccessible > 0 { title += " · 部分未读取" }
        if count > 1 { title += " · \(count) 项" }
        if !finished || measured.cancelled { title += "…" }
        return title
    }

    static func cached(_ url: URL) -> MeasuredSize? {
        let key = url.standardizedFileURL.path
        let modified = modificationDate(url)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[key] else { return nil }
        if Date().timeIntervalSince(entry.stored) > 10 || entry.modified != modified || entry.measured.cancelled {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry.measured
    }

    static func store(_ measured: MeasuredSize, for url: URL) {
        guard !measured.cancelled, measured.inaccessible == 0 else { return }
        let key = url.standardizedFileURL.path
        let modified = modificationDate(url)
        cacheLock.lock()
        if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
        cache[key] = CacheEntry(measured: measured, modified: modified)
        cacheLock.unlock()
    }

    static func measureAll(_ urls: [URL], shouldCancel: () -> Bool = { false },
                           didUpdate: ((MeasuredSize) -> Void)? = nil) -> MeasuredSize {
        var total = MeasuredSize()
        for url in urls {
            if shouldCancel() {
                total.cancelled = true
                break
            }
            let part: MeasuredSize
            if let cached = cached(url) {
                part = cached
            } else {
                part = measure(url, shouldCancel: shouldCancel) { snapshot in
                    var running = total
                    running.add(snapshot)
                    didUpdate?(running)
                }
                if !part.cancelled { store(part, for: url) }
            }
            total.add(part)
            didUpdate?(total)
            if part.cancelled { break }
        }
        return total
    }

    static func measure(_ url: URL, shouldCancel: () -> Bool = { false },
                        didUpdate: ((MeasuredSize) -> Void)? = nil) -> MeasuredSize {
        var result = MeasuredSize()
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey,
            .fileSizeKey, .fileAllocatedSizeKey,
        ]
        func publish() { didUpdate?(result) }
        func add(_ values: URLResourceValues, directory: Bool) {
            if directory { result.folders += 1; return }
            result.logical += max(0, Int64(values.fileSize ?? 0))
            result.allocated += max(0, Int64(values.fileAllocatedSize ?? values.fileSize ?? 0))
            result.files += 1
        }

        guard let root = try? url.resourceValues(forKeys: keys) else {
            result.inaccessible += 1
            return result
        }
        let isLink = root.isSymbolicLink == true
        let isDirectory = root.isDirectory == true && !isLink
        add(root, directory: isDirectory)
        guard isDirectory else {
            publish()
            return result
        }

        let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in
                result.inaccessible += 1
                return true
            })
        guard let enumerator else { result.inaccessible += 1; return result }
        var seen = 0
        while let item = enumerator.nextObject() as? URL {
            if shouldCancel() {
                result.cancelled = true
                break
            }
            guard let values = try? item.resourceValues(forKeys: keys) else {
                result.inaccessible += 1
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                add(values, directory: false)
            } else {
                add(values, directory: values.isDirectory == true)
            }
            seen += 1
            if seen % 80 == 0 { publish() }
        }
        publish()
        return result
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
