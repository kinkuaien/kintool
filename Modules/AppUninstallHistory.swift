import Foundation

struct AppUninstallRecord: Codable {
    let date: Date
    let name: String
    let bundleID: String
    let originalPath: String
    let movedDataItems: Int
    let skippedDataItems: Int
}

struct AppUninstallHistory {
    private static let key = "appUninstallHistory"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func records() throws -> [AppUninstallRecord] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return try PropertyListDecoder().decode([AppUninstallRecord].self, from: data)
    }

    func record(_ entry: AppUninstallRecord) throws {
        let latest = [entry] + (try records()).prefix(99)
        let data = try PropertyListEncoder().encode(latest)
        defaults.set(data, forKey: Self.key)
    }
}
