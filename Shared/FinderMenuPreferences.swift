import Foundation

struct FinderMenuPreferences: Equatable {
    static let domain = "local.kinkuaienkin.mactoolkit.finder-menu" as CFString
    private static let key = "menuOptions" as CFString
    private static let foldersKey = "watchedFolderPaths" as CFString
    static let watchedFoldersChanged = Notification.Name("local.kinkuaienkin.mactoolkit.finder-menu.watchedFoldersChanged")
    private static let pdfPreviewKey = "pdfPreviewEnabled"

    private var options: [String: Bool] = [:]
    var watchedFolderPaths: [String] = []

    static func normalizedPaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.compactMap { path in
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
            let clean = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            return clean != "/" && seen.insert(clean).inserted ? clean : nil
        }
    }

    var sizeOnly: Bool {
        get { options["sizeOnly"] ?? false }
        set { options["sizeOnly"] = newValue }
    }

    var backgroundSize: Bool {
        get { options["backgroundSize"] ?? true }
        set { options["backgroundSize"] = newValue }
    }

    var localVolumes: Bool {
        get { options["localVolumes"] ?? false }
        set { options["localVolumes"] = newValue }
    }

    var pdfPreviewEnabled: Bool {
        get { options[Self.pdfPreviewKey] ?? true }
        set { options[Self.pdfPreviewKey] = newValue }
    }

    func isEnabled(_ command: FinderCommand) -> Bool { options[command.rawValue] ?? true }

    mutating func setEnabled(_ enabled: Bool, for command: FinderCommand) {
        options[command.rawValue] = enabled
    }

    func shows(_ command: FinderCommand) -> Bool {
        if sizeOnly { return command == .showSize }
        return isEnabled(command) && (command != .previewPDF || pdfPreviewEnabled)
    }

    static func read() -> Self {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let value = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let folders = CFPreferencesCopyValue(foldersKey, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return Self(options: value as? [String: Bool] ?? [:],
                    watchedFolderPaths: normalizedPaths(folders as? [String] ?? []))
    }

    @discardableResult
    func save() -> Bool {
        CFPreferencesSetValue(Self.key, options as CFDictionary, Self.domain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue(Self.foldersKey, Self.normalizedPaths(watchedFolderPaths) as CFArray, Self.domain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
