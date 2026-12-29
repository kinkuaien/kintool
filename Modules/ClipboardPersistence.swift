import Foundation

/// Copy events can arrive faster than large histories can be serialized.
/// Keep only the newest pending revision. Explicit edits and clears wait for
/// any in-flight write so older copies can never overwrite the user's choice.
final class ClipboardPersistence {
    private let file: URL
    private let queue = DispatchQueue(label: "kintool.clipboard.save", qos: .utility)
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var pending: (UInt64, ClipboardHistory)?

    init(file: URL) { self.file = file }

    func stage(_ history: ClipboardHistory, onFailure: @escaping () -> Void) {
        lock.lock()
        revision &+= 1
        pending = (revision, history)
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            let next = pending
            pending = nil
            lock.unlock()
            guard let (ticket, updated) = next else { return }
            do {
                try autoreleasepool { try updated.save(to: file) }
            } catch {
                DispatchQueue.main.async { [self] in
                    lock.lock()
                    let current = revision == ticket
                    lock.unlock()
                    if current { onFailure() }
                }
            }
        }
    }

    func saveNow(_ history: ClipboardHistory) throws {
        lock.lock()
        revision &+= 1
        pending = nil
        lock.unlock()
        try queue.sync { try history.save(to: file) }
    }

    func flush() { queue.sync {} }
}

struct ClipboardRecordingPolicy {
    var excludedIDs: Set<String> = []
    private(set) var lastExcluded = false

    mutating func activated(_ identifier: String?) -> Bool {
        let wasExcluded = lastExcluded
        lastExcluded = isExcluded(identifier)
        // Never ingest a value left by an excluded app during a quick switch.
        return wasExcluded || lastExcluded
    }

    func isExcluded(_ identifier: String?) -> Bool {
        if excludedIDs.isEmpty { return false }
        guard let identifier else { return true }
        return excludedIDs.contains(identifier)
    }
}
