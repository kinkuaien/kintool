import Foundation

enum FocusStatus: Equatable {
    case inactive, doNotDisturb, otherFocus, unavailable

    var title: String {
        switch self {
        case .inactive: "免打扰已关闭"
        case .doNotDisturb: "免打扰已开启"
        case .otherFocus: "其他专注模式已开启"
        case .unavailable: "无法读取专注状态"
        }
    }

    private struct Store: Decodable {
        struct Entry: Decodable {
            struct Record: Decodable {
                let assertionDetails: Details
            }

            struct Details: Decodable {
                let assertionDetailsModeIdentifier: String
            }

            let storeAssertionRecords: [Record]?
        }

        let data: [Entry]
    }

    static func decode(_ data: Data) -> Self {
        guard let store = try? JSONDecoder().decode(Store.self, from: data), store.data.count == 1,
              let entry = store.data.first else { return .unavailable }
        let active = (entry.storeAssertionRecords ?? []).map(\.assertionDetails.assertionDetailsModeIdentifier)
        if active.isEmpty { return .inactive }
        guard active.allSatisfy({ !$0.isEmpty }) else { return .unavailable }
        return active.contains("com.apple.donotdisturb.mode.default") ? .doNotDisturb : .otherFocus
    }

    static func read() -> Self {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
        guard let reader = try? FileHandle(forReadingFrom: file) else { return .unavailable }
        defer { try? reader.close() }
        // The database can contain other Focus records. Read only the current mode identifiers.
        let maxSize = 1024 * 1024
        guard let bytes = try? reader.read(upToCount: maxSize + 1), bytes.count <= maxSize else {
            return .unavailable
        }
        return decode(bytes)
    }
}
