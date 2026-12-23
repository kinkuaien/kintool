import Foundation
import Darwin

enum AppLeftovers {
    struct Entry {
        let kind: String
        let url: URL
        private let device: dev_t
        private let inode: ino_t
        private let created: timespec

        init?(kind: String, url: URL) {
            guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0, [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { return nil }
            self.kind = kind
            self.url = url
            device = info.st_dev
            inode = info.st_ino
            created = info.st_birthtimespec
        }

        func stillMatches() -> Bool {
            guard let latest = Entry(kind: kind, url: url) else { return false }
            return latest.device == device && latest.inode == inode && latest.created.tv_sec == created.tv_sec
                && latest.created.tv_nsec == created.tv_nsec
        }
    }

    struct Scan {
        var entries: [Entry] = []
        var unavailable: [URL] = []
    }

    static func scan(bundleID: String, library: URL) -> Scan {
        let components = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2, !bundleID.lowercased().hasPrefix("com.apple."),
              components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy {
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
              } }) else { return Scan() }

        let exactPaths = [
            ("偏好设置", "Preferences", bundleID + ".plist"),
            ("缓存", "Caches", bundleID),
            ("日志", "Logs", bundleID),
            ("窗口恢复记录", "Saved Application State", bundleID + ".savedState"),
            ("应用支持数据", "Application Support", bundleID),
            ("应用容器", "Containers", bundleID),
        ]
        let root = library.resolvingSymlinksInPath().standardizedFileURL
        var result = Scan()
        for (kind, relativeFolder, name) in exactPaths {
            let url = root.appendingPathComponent(relativeFolder, isDirectory: true).appendingPathComponent(name)
            if let entry = Entry(kind: kind, url: url) {
                result.entries.append(entry)
            } else {
                var info = stat()
                let status = lstat(url.path, &info)
                if status == 0 || (errno != ENOENT && errno != ENOTDIR) { result.unavailable.append(url) }
            }
        }
        return result
    }
}
