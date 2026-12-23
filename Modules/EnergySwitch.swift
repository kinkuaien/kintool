import Foundation

struct EnergyProfile: Equatable {
    enum Source: String, CaseIterable {
        case battery = "Battery Power"
        case adapter = "AC Power"

        var title: String { self == .battery ? "使用电池" : "使用外接电源" }
        var argument: String { self == .battery ? "-b" : "-c" }
    }

    enum Mode: Int, CaseIterable {
        case automatic, low, high

        var title: String {
            switch self {
            case .automatic: "自动"
            case .low: "低电量"
            case .high: "高性能"
            }
        }
    }

    let source: Source
    let mode: Mode
    let supportsHighPower: Bool

    static func parse(_ text: String) -> [Self] {
        var profiles: [Self] = []
        var source: Source?
        var low: Int?
        var power: Int?

        func appendProfile() {
            guard let source, let raw = power ?? low, let mode = Mode(rawValue: raw) else { return }
            profiles.append(Self(source: source, mode: mode, supportsHighPower: power != nil))
        }

        for line in text.split(whereSeparator: \.isNewline) {
            if line.last == ":" {
                appendProfile()
                source = Source(rawValue: String(line.dropLast()))
                low = nil
                power = nil
            } else {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count == 2 else { continue }
                if parts[0] == "lowpowermode" { low = Int(parts[1]) }
                if parts[0] == "powermode" { power = Int(parts[1]) }
            }
        }
        appendProfile()
        return profiles
    }

    static func read() -> [Self] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "custom"]
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do { try process.run() } catch { return [] }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: bytes, encoding: .utf8) else { return [] }
        return parse(text)
    }

    func command(for target: Mode) -> String? {
        guard target != .high || supportsHighPower else { return nil }
        let key = supportsHighPower ? "powermode" : "lowpowermode"
        return "/usr/bin/pmset \(source.argument) \(key) \(target.rawValue)"
    }
}
