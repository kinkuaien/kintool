import Foundation

struct ShelfFile: Codable {
    private let bookmark: Data?
    private let originalURL: URL

    init(_ url: URL) {
        originalURL = url.standardizedFileURL
        bookmark = try? originalURL.bookmarkData(options: .minimalBookmark)
    }

    var url: URL {
        var stale = false
        if let bookmark, let resolved = try? URL(resolvingBookmarkData: bookmark,
                                                  options: [.withoutUI, .withoutMounting],
                                                  relativeTo: nil, bookmarkDataIsStale: &stale),
           resolved.isFileURL {
            return resolved.standardizedFileURL
        }
        return originalURL
    }
}

struct ShelfEntry: Codable {
    enum Location: Codable {
        case reference(ShelfFile)
        case savedCopy(name: String)
    }

    let id: UUID
    let location: Location

    init(id: UUID = UUID(), location: Location) {
        self.id = id
        self.location = location
    }

    var isCopy: Bool {
        if case .savedCopy = location { return true }
        return false
    }
}

struct ShelfSection: Codable, Identifiable {
    let id: UUID
    var name: String
    var entries: [ShelfEntry]

    init(name: String, entries: [ShelfEntry] = []) {
        self.id = UUID()
        self.name = name
        self.entries = entries
    }
}

struct ShelfLibrary: Codable {
    private(set) var sections: [ShelfSection]

    init(legacyFiles: [ShelfFile] = []) {
        sections = [ShelfSection(name: "默认分区", entries: legacyFiles.map { ShelfEntry(location: .reference($0)) })]
    }

    mutating func addSection(named name: String) -> UUID {
        let section = ShelfSection(name: name)
        sections.append(section)
        return section.id
    }

    mutating func renameSection(_ id: UUID, to name: String) {
        guard let index = index(of: id) else { return }
        sections[index].name = name
    }

    mutating func add(_ entries: [ShelfEntry], to id: UUID) {
        guard let index = index(of: id) else { return }
        var references = Set(sections[index].entries.compactMap { entry -> URL? in
            if case let .reference(file) = entry.location { return file.url }
            return nil
        })
        for entry in entries {
            if case let .reference(file) = entry.location, !references.insert(file.url).inserted { continue }
            sections[index].entries.append(entry)
        }
    }

    mutating func remove(_ ids: Set<UUID>, from id: UUID) {
        guard let index = index(of: id) else { return }
        sections[index].entries.removeAll { ids.contains($0.id) }
    }

    mutating func move(_ ids: Set<UUID>, from source: UUID, to target: UUID) {
        guard source != target, let index = index(of: source), self.index(of: target) != nil else { return }
        let entries = sections[index].entries.filter { ids.contains($0.id) }
        add(entries, to: target)
        remove(ids, from: source)
    }

    mutating func removeSection(_ id: UUID) {
        guard let index = index(of: id), index != 0 else { return }
        let entries = sections.remove(at: index).entries
        add(entries, to: sections[0].id)
    }

    private func index(of id: UUID) -> Int? { sections.firstIndex { $0.id == id } }
}

struct ShelfStorage {
    let directory: URL

    static var local: Self {
        Self(directory: URL.applicationSupportDirectory
            .appendingPathComponent("kintool", isDirectory: true)
            .appendingPathComponent("Shelf", isDirectory: true))
    }

    private var manifest: URL { directory.appendingPathComponent("Library.plist") }
    var copies: URL { directory.appendingPathComponent("Copies", isDirectory: true) }

    func load(legacyData: Data?) throws -> ShelfLibrary {
        let decoder = PropertyListDecoder()
        do {
            let library = try decoder.decode(ShelfLibrary.self, from: Data(contentsOf: manifest))
            guard !library.sections.isEmpty, Set(library.sections.map(\.id)).count == library.sections.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let entries = library.sections.flatMap(\.entries)
            guard Set(entries.map(\.id)).count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
            for entry in entries {
                if case let .savedCopy(name) = entry.location { try FileActions.validateName(name) }
            }
            return library
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let files = try legacyData.map { try decoder.decode([ShelfFile].self, from: $0) } ?? []
            return ShelfLibrary(legacyFiles: files)
        }
    }

    func save(_ library: ShelfLibrary) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try PropertyListEncoder().encode(library)
        try data.write(to: manifest, options: .atomic)
    }

    func url(for entry: ShelfEntry) -> URL? {
        switch entry.location {
        case let .reference(file): return file.url
        case let .savedCopy(name):
            let container = copyContainer(entry.id)
            guard container.resolvingSymlinksInPath().standardizedFileURL.path ==
                    copies.resolvingSymlinksInPath().appendingPathComponent(entry.id.uuidString).path else { return nil }
            return container.appendingPathComponent(name)
        }
    }

    func makeCopy(of url: URL) throws -> ShelfEntry {
        let source = url.resolvingSymlinksInPath().standardizedFileURL
        let properties = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isAliasFileKey])
        guard properties.isAliasFile != true, properties.isRegularFile == true || properties.isDirectory == true
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = url.standardizedFileURL.lastPathComponent
        try FileActions.validateName(name)
        let entry = ShelfEntry(location: .savedCopy(name: name))
        let manager = FileManager.default
        let container = copyContainer(entry.id)
        try manager.createDirectory(at: copies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try FileActions.perform(.copy, on: .init(source: source, destination: container.appendingPathComponent(name)))
        } catch {
            try? manager.removeItem(at: container)
            throw error
        }
        return entry
    }

    func trashCopy(_ entry: ShelfEntry) throws {
        guard entry.isCopy else { return }
        guard let item = url(for: entry) else { throw CocoaError(.fileWriteInvalidFileName) }
        do {
            try FileManager.default.trashItem(at: item, resultingItemURL: nil)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // The user may already have removed a copy in Finder.
        }
        _ = rmdir(copyContainer(entry.id).path)
    }

    private func copyContainer(_ id: UUID) -> URL {
        copies.appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
