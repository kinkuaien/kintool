import Foundation

enum MenuTelemetry: Int, CaseIterable, Identifiable {
    case both, temperature, memory, off

    var id: Self { self }
    var title: String {
        switch self {
        case .both: "温度和内存"
        case .temperature: "仅芯片温度"
        case .memory: "仅内存"
        case .off: "隐藏"
        }
    }

    func text(chip: ChipTemperature?, memory: MemorySnapshot?) -> String {
        var parts: [String] = []
        if self == .both || self == .temperature, let chip { parts.append(chip.menuText) }
        if self == .both || self == .memory, let memory { parts.append("内存\(memory.percent)%") }
        return parts.joined(separator: " ")
    }
}

enum SampleInterval: Int, CaseIterable, Identifiable {
    case fast = 5, normal = 15, quiet = 30, slow = 60

    var id: Self { self }
    var seconds: TimeInterval { TimeInterval(rawValue) }
}

struct SystemReading {
    var date: Date
    var battery: BatteryTelemetry?
    var memory: MemorySnapshot?
    var thermal: ThermalSnapshot
    var chip: ChipTemperature?

    static func read() -> Self {
        var battery = BatteryTelemetry.read()
        let temperatures = HardwareTemperature.readSensors()
        if battery?.temperature == nil { battery?.temperature = temperatures.battery }
        return Self(date: Date(), battery: battery, memory: .read(), thermal: .read(), chip: temperatures.chip)
    }
}

struct TrendSample: Equatable, Identifiable {
    let date: Date
    let chip: Double?
    let memory: Int?
    let battery: Int?
    let batteryDegrees: Double?
    let watts: Double?
    let onPower: Bool?
    let interval: TimeInterval
    var id: Date { date }

    init(_ reading: SystemReading, interval: SampleInterval) {
        date = reading.date
        chip = reading.chip?.hotspot
        memory = reading.memory?.percent
        battery = reading.battery?.percent
        batteryDegrees = reading.battery?.temperature
        watts = reading.battery?.watts
        onPower = reading.battery?.onPower
        self.interval = interval.seconds
    }

    func follows(_ previous: Self) -> Bool {
        date.timeIntervalSince(previous.date) <= max(interval, previous.interval) * 2.5
    }
}

// In-memory only. Never synthesize readings for sleep periods or missing sensors.
struct TelemetryHistory: Equatable {
    private(set) var samples: [TrendSample] = []

    mutating func record(_ sample: TrendSample) {
        if let previous = samples.last {
            if previous.date > sample.date { samples.removeAll(keepingCapacity: true) }
            else if sample.date.timeIntervalSince(previous.date) < 2 { samples.removeLast() }
        }
        let earliest = sample.date.addingTimeInterval(-3600)
        samples.removeAll { $0.date < earliest }
        samples.append(sample)
        if samples.count > 721 { samples.removeFirst(samples.count - 721) }
    }
}

// One alert per excursion, including when a preference is changed while above the limit.
struct ThresholdWarning {
    private(set) var active = false

    mutating func update(_ value: Double?, limit: Double, margin: Double) -> Bool {
        guard let value else { active = false; return false }
        if active {
            if value <= limit - margin { active = false }
            return false
        }
        active = value >= limit
        return active
    }
}

enum TrendMetric: String, CaseIterable, Identifiable {
    case memory = "内存", chip = "芯片温度", charge = "电量", battery = "电池温度", power = "净功率"

    var id: Self { self }

    func value(_ sample: TrendSample) -> Double? {
        switch self {
        case .memory: sample.memory.map(Double.init)
        case .chip: sample.chip
        case .charge: sample.battery.map(Double.init)
        case .battery: sample.batteryDegrees
        case .power: sample.watts
        }
    }

    func format(_ number: Double) -> String {
        switch self {
        case .memory, .charge: String(format: "%.0f%%", number)
        case .chip, .battery: String(format: "%.1f °C", number)
        case .power: String(format: "%.1f W", number)
        }
    }

    struct Point: Identifiable {
        let date: Date
        let value: Double
        let segment: Int
        let onPower: Bool?
        var id: Date { date }
    }

    func series(_ samples: [TrendSample], since start: Date) -> [Point] {
        var result = [Point]()
        var prior: TrendSample?
        var segment = 0
        for sample in samples where sample.date >= start {
            guard let value = value(sample), value.isFinite else {
                prior = nil
                continue
            }
            if let previous = prior, sample.follows(previous) {
                // Same continuous run.
            } else {
                segment += 1
            }
            result.append(Point(date: sample.date, value: value, segment: segment, onPower: sample.onPower))
            prior = sample
        }
        return result
    }
}
