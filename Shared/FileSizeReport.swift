import Foundation
import Darwin

struct MeasuredSize: Equatable {
    var logical: Int64 = 0
    var allocated: Int64 = 0
    var files = 0
    var folders = 0
    var inaccessible = 0
    var cancelled = false
    var overflowed = false

    private mutating func addBytes(logical bytes: Int64, disk: Int64) {
        let sum = logical.addingReportingOverflow(max(0, bytes))
        let onDisk = allocated.addingReportingOverflow(max(0, disk))
        logical = sum.overflow ? .max : sum.partialValue
        allocated = onDisk.overflow ? .max : onDisk.partialValue
        overflowed = overflowed || sum.overflow || onDisk.overflow
    }

    mutating func addFile(_ info: stat) {
        let disk = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
        addBytes(logical: info.st_size, disk: disk.overflow ? .max : disk.partialValue)
        overflowed = overflowed || disk.overflow
        files += 1
    }

    mutating func add(_ other: MeasuredSize) {
        addBytes(logical: other.logical, disk: other.allocated)
        overflowed = overflowed || other.overflowed
        files += other.files
        folders += other.folders
        inaccessible += other.inaccessible
        cancelled = cancelled || other.cancelled
    }
}

enum FileSizeReport {
    private struct DirectoryStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }

    private struct CacheEntry {
        let measured: MeasuredSize
        let stamp: DirectoryStamp
        let stored = ProcessInfo.processInfo.systemUptime
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: CacheEntry] = [:]

    static func formatted(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 字节" }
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

    static func menuTitle(_ measured: MeasuredSize, count: Int, finished: Bool) -> String {
        if !finished && measured.files == 0 && measured.folders == 0 && measured.logical == 0 && !measured.cancelled {
            return "kintool · 大小 计算中…"
        }
        if finished && measured.logical == 0 && measured.files == 0 && measured.folders == 0 && measured.inaccessible > 0 {
            return "kintool · 大小 无法读取"
        }
        if measured.overflowed { return "kintool · 大小 超出统计范围" }
        var title = "kintool · 大小 \(formatted(measured.logical))"
        if finished && abs(measured.allocated - measured.logical) > 65_536 {
            title += " · 磁盘 \(formatted(measured.allocated))"
        }
        if measured.inaccessible > 0 { title += " · 部分未读取" }
        if count > 1 { title += " · \(count) 项" }
        if !finished || measured.cancelled { title += " · 计算中…" }
        return title
    }

    private static func cached(_ path: String, stamp: DirectoryStamp) -> MeasuredSize? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[path] else { return nil }
        guard ProcessInfo.processInfo.systemUptime - entry.stored < 10, entry.stamp == stamp else {
            cache.removeValue(forKey: path)
            return nil
        }
        return entry.measured
    }

    private static func store(_ measured: MeasuredSize, path: String, stamp: DirectoryStamp) {
        guard !measured.cancelled, measured.inaccessible == 0, !measured.overflowed else { return }
        var current = stat()
        guard lstat(path, &current) == 0, DirectoryStamp(current) == stamp else { return }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cache.count >= 512, let oldest = cache.min(by: { $0.value.stored < $1.value.stored }) {
            cache.removeValue(forKey: oldest.key)
        }
        cache[path] = CacheEntry(measured: measured, stamp: stamp)
    }

    static func measureAll(_ urls: [URL], shouldCancel: () -> Bool = { false },
                           didUpdate: ((MeasuredSize) -> Void)? = nil) -> MeasuredSize {
        var total = MeasuredSize()
        for (index, url) in urls.enumerated() {
            if shouldCancel() { total.cancelled = true; break }
            let part = measure(url, useCache: true, shouldCancel: shouldCancel) { snapshot in
                var running = total
                running.add(snapshot)
                didUpdate?(running)
            }
            total.add(part)
            if part.cancelled { break }
            if index % 128 == 127 { didUpdate?(total) }
        }
        didUpdate?(total)
        return total
    }

    static func measure(_ url: URL, useCache: Bool = false, shouldCancel: () -> Bool = { false },
                        didUpdate: ((MeasuredSize) -> Void)? = nil) -> MeasuredSize {
        if shouldCancel() { return MeasuredSize(cancelled: true) }
        let path = url.path
        var root = stat()
        guard url.isFileURL, !path.utf8.contains(0), lstat(path, &root) == 0 else {
            return MeasuredSize(inaccessible: 1)
        }
        var result = MeasuredSize()
        guard root.st_mode & S_IFMT == S_IFDIR else {
            result.addFile(root)
            return result
        }
        let stamp = DirectoryStamp(root)
        if useCache, let value = cached(path, stamp: stamp) { return value }

        // FTS_PHYSICAL counts the link itself. Never change Finder's working
        // directory or walk a nested mount while calculating its parent's size.
        guard let buffer = strdup(path) else { return MeasuredSize(inaccessible: 1) }
        defer { free(buffer) }
        let args: [UnsafeMutablePointer<CChar>?] = [buffer, nil]
        guard let tree = fts_open(args, FTS_NOCHDIR | FTS_PHYSICAL | FTS_XDEV, nil) else {
            return MeasuredSize(inaccessible: 1)
        }
        defer { fts_close(tree) }
        var seen = 0
        while true {
            if seen % 32 == 0, shouldCancel() { result.cancelled = true; break }
            errno = 0
            guard let next = fts_read(tree) else {
                if errno != 0 { result.inaccessible += 1 }
                break
            }
            let entry = next.pointee
            switch Int32(entry.fts_info) {
            case FTS_D:
                if entry.fts_statp.pointee.st_dev != root.st_dev { result.inaccessible += 1 }
                else { result.folders += 1 }
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                result.addFile(entry.fts_statp.pointee)
            case FTS_DP: break
            default: result.inaccessible += 1
            }
            seen += 1
            if seen % 256 == 0 { didUpdate?(result) }
        }
        if useCache { store(result, path: path, stamp: stamp) }
        return result
    }
}
