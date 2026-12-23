import AppKit
import Darwin
import NativeArchive

enum EncryptedZIP {
    enum Failure: LocalizedError {
        case operation, unsupportedItem, invalidPassword, emptyArchive

        var errorDescription: String? {
            switch self {
            case .operation: "无法处理加密 ZIP。请检查密码、归档完整性和磁盘空间。"
            case .unsupportedItem: "加密 ZIP 仅支持普通文件和目录。"
            case .emptyArchive: "请至少选择一个非空文件。空目录和零字节文件没有可加密的内容。"
            case .invalidPassword: "请输入非空密码，最长 512 字节。"
            }
        }
    }

    static func validatePassword(_ password: String) throws {
        guard !password.isEmpty, password.utf8.count <= 512, !password.utf8.contains(0) else {
            throw Failure.invalidPassword
        }
    }

    static func create(from sources: [URL], at destination: URL, password: String) throws {
        try validatePassword(password)
        guard let writer = archive_write_new() else { throw Failure.operation }
        defer { archive_write_free(writer) }
        try check(archive_write_set_format_zip(writer))
        try check(archive_write_set_format_option(writer, "zip", "encryption", "aes256"))
        try check(archive_write_set_format_option(writer, "zip", "hdrcharset", "UTF-8"))
        try check(archive_write_set_passphrase(writer, password))
        try check(archive_write_open_filename(writer, destination.path))
        var containsData = false
        for source in sources {
            if try append(source, named: source.lastPathComponent, to: writer) { containsData = true }
        }
        guard containsData else { throw Failure.emptyArchive }
        try check(archive_write_close(writer))
    }

    private static func append(_ url: URL, named name: String, to writer: OpaquePointer) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Failure.operation }
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { throw Failure.unsupportedItem }
        guard let entry = archive_entry_new() else { throw Failure.operation }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname_utf8(entry, type == S_IFDIR ? name + "/" : name)
        archive_entry_set_filetype(entry, UInt32(type))
        archive_entry_set_perm(entry, type == S_IFDIR ? 0o755 : 0o644)
        archive_entry_set_size(entry, type == S_IFDIR ? 0 : info.st_size)

        if type == S_IFDIR {
            try check(archive_write_header(writer, entry))
            try check(archive_write_finish_entry(writer))
            var containsData = false
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                if try append(child, named: name + "/" + child.lastPathComponent, to: writer) { containsData = true }
            }
            return containsData
        }

        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.operation }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_size == info.st_size else { throw Failure.operation }
        try check(archive_write_header(writer, entry))
        var remaining = info.st_size
        while remaining > 0 {
            guard let bytes = try file.read(upToCount: Int(min(remaining, 64 * 1024))), !bytes.isEmpty,
                  bytes.withUnsafeBytes({ archive_write_data(writer, $0.baseAddress, $0.count) }) == bytes.count
            else { throw Failure.operation }
            remaining -= Int64(bytes.count)
        }
        try check(archive_write_finish_entry(writer))
        return info.st_size > 0
    }

    /// Extract into an empty private staging directory. Only this routine can create its contents.
    static func extract(_ source: URL, into staging: URL, password: String) throws {
        try validatePassword(password)
        guard let reader = archive_read_new() else { throw Failure.operation }
        defer { archive_read_free(reader) }
        try check(archive_read_support_format_zip(reader))
        try check(archive_read_add_passphrase(reader, password))
        try check(archive_read_open_filename(reader, source.path, 64 * 1024))
        var entry: OpaquePointer?
        while true {
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            try check(status)
            guard let entry, let path = archive_entry_pathname_utf8(entry),
                  let name = String(validatingUTF8: path),
                  archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil else {
                throw Failure.unsupportedItem
            }
            let type = archive_entry_filetype(entry)
            guard type == UInt32(S_IFREG) || type == UInt32(S_IFDIR) else { throw Failure.unsupportedItem }
            let target = try destination(for: name, in: staging)
            if type == UInt32(S_IFDIR) {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                try check(archive_read_data_skip(reader))
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let descriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { throw Failure.operation }
                let result = archive_read_data_into_fd(reader, descriptor)
                let closed = close(descriptor)
                try check(result)
                try check(closed)
            }
        }
    }

    private static func destination(for name: String, in staging: URL) throws -> URL {
        // Reject absolute paths and traversal before touching disk. Ignore the
        // leading "./" emitted by common ZIP writers.
        guard !name.hasPrefix("/") else { throw Failure.unsupportedItem }
        let components = name.split(separator: "/").drop(while: { $0 == "." })
        guard !components.isEmpty, components.allSatisfy({ $0 != ".." && $0 != "." }) else {
            throw Failure.unsupportedItem
        }
        return components.reduce(staging) { $0.appendingPathComponent(String($1)) }
    }

    private static func check(_ status: Int32) throws {
        guard status == 0 else { throw Failure.operation }
    }
}

@MainActor
final class ZIPPasswordField: NSSecureTextField {
    init(placeholder: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 310, height: 24))
        placeholderString = placeholder
        setAccessibilityLabel(placeholder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
