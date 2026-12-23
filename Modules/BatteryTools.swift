import AppKit
import Darwin
import IOKit
import IOKit.ps

struct BatteryTelemetry: Equatable {
    var percent: Int?
    var onPower: Bool
    var charging: Bool
    var minutes: Int?
    var temperature: Double?
    var cycles: Int?
    var currentCapacity: Int?
    var fullCapacity: Int?
    var designCapacity: Int?
    var watts: Double?

    var health: Int? {
        guard let fullCapacity, let designCapacity, designCapacity > 0 else { return nil }
        return min(100, Int((Double(fullCapacity) / Double(designCapacity) * 100).rounded()))
    }

    var source: String {
        charging ? "外接电源 · 正在充电" : (onPower ? "外接电源" : "电池供电")
    }

    var estimatedTime: String? {
        guard let estimatedMinutes else { return nil }
        return "\(estimatedMinutes / 60) 小时 \(estimatedMinutes % 60) 分钟"
    }

    var estimatedMinutes: Int? {
        guard let minutes, (1...1_439).contains(minutes), charging || !onPower else { return nil }
        return minutes
    }

    static func read() -> BatteryTelemetry? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] ?? []
        guard let battery = sources.lazy.compactMap({
            IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any]
        }).first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else { return nil }

        let charging = battery[kIOPSIsChargingKey] as? Bool == true
        let onPower = battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
        var percent: Int?
        if let current = battery[kIOPSCurrentCapacityKey] as? Int,
           let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0 {
            percent = Int((Double(max(0, min(current, maximum))) / Double(maximum) * 100).rounded())
        }
        let metrics = registryMetrics()
        return BatteryTelemetry(percent: percent, onPower: onPower, charging: charging,
                                minutes: battery[timeKey] as? Int, temperature: degrees(metrics["Temperature"] as? Int),
                                cycles: metrics["CycleCount"] as? Int,
                                currentCapacity: positive(metrics["AppleRawCurrentCapacity"]),
                                fullCapacity: positive(metrics["AppleRawMaxCapacity"]),
                                designCapacity: positive(metrics["DesignCapacity"]),
                                watts: power(voltage: metrics["Voltage"] as? Int, amperage: metrics["Amperage"] as? NSNumber))
    }

    static func power(voltage: Int?, amperage: NSNumber?) -> Double? {
        guard let voltage, (1...100_000).contains(voltage), let amperage else { return nil }
        let milliamps = amperage.int64Value
        guard (-100_000...100_000).contains(milliamps) else { return nil }
        return Double(voltage) * Double(milliamps) / 1_000_000
    }

    private static func positive(_ input: Any?) -> Int? {
        guard let value = input as? Int, (1...100_000).contains(value) else { return nil }
        return value
    }

    static func degrees(_ value: Int?) -> Double? {
        guard let value, (-2_000...9_000).contains(value), value != 0 else { return nil }
        return Double(value) / 100
    }

    private static func registryMetrics() -> [String: Any] {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard root != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(root) }

        func property(_ object: io_registry_entry_t, _ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(object, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        var metrics = property(root, "BatteryData") as? [String: Any] ?? [:]
        for key in ["Temperature", "CycleCount", "Voltage", "Amperage", "DesignCapacity",
                    "AppleRawCurrentCapacity", "AppleRawMaxCapacity"] where metrics[key] == nil {
            metrics[key] = property(root, key)
        }
        if degrees(metrics["Temperature"] as? Int) == nil {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(root, kIOServicePlane, &children) == KERN_SUCCESS {
                defer { IOObjectRelease(children) }
                while case let child = IOIteratorNext(children), child != IO_OBJECT_NULL {
                    defer { IOObjectRelease(child) }
                    if let battery = property(child, "BatteryData") as? [String: Any],
                       degrees(battery["Temperature"] as? Int) != nil {
                        metrics["Temperature"] = battery["Temperature"]
                        break
                    }
                }
            }
        }
        return metrics
    }
}

struct MemorySnapshot: Equatable {
    var used: UInt64
    var total: UInt64
    var pressure: String

    var percent: Int {
        guard total > 0 else { return 0 }
        return min(100, Int((Double(used) / Double(total) * 100).rounded()))
    }

    var label: String { "\(Self.text(used)) / \(Self.text(total))" }

    static func read() -> MemorySnapshot? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var page: vm_size_t = 0
        guard host_page_size(mach_host_self(), &page) == KERN_SUCCESS, page > 0 else { return nil }
        var total: UInt64 = 0
        var length = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &total, &length, nil, 0) == 0, total > 0 else { return nil }
        let usedPages = UInt64(statistics.active_count) + UInt64(statistics.inactive_count)
            + UInt64(statistics.wire_count) + UInt64(statistics.compressor_page_count)
        let used = min(total, usedPages * UInt64(page))
        return MemorySnapshot(used: used, total: total, pressure: pressure(statistics))
    }

    private static func pressure(_ statistics: vm_statistics64) -> String {
        let denominator = Double(statistics.free_count) + Double(statistics.inactive_count) + Double(statistics.purgeable_count)
        guard denominator > 0 else { return "紧张" }
        let ratio = (Double(statistics.compressor_page_count) + Double(statistics.speculative_count)) / denominator
        if ratio >= 1.2 { return "紧张" }
        if ratio >= 0.5 { return "偏高" }
        return "正常"
    }

    private static func text(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}

struct ThermalSnapshot: Equatable {
    var state: ProcessInfo.ThermalState

    var title: String {
        switch state {
        case .nominal: "正常"
        case .fair: "略高"
        case .serious: "偏高"
        case .critical: "严重"
        @unknown default: "未知"
        }
    }

    var detail: String { "系统温控\(title)" }

    static func read() -> ThermalSnapshot {
        ThermalSnapshot(state: ProcessInfo.processInfo.thermalState)
    }
}

enum BatteryMenuStyle: Int, CaseIterable, Identifiable {
    case off, icon, percent, both, time

    var id: Self { self }
    var title: String {
        switch self {
        case .off: "kintool 图标"
        case .icon: "电池图标"
        case .percent: "电量百分比"
        case .both: "电池 + 百分比"
        case .time: "电池 + 预计时间"
        }
    }
}

@MainActor
final class BatteryTools: NSObject {
    private let defaults = UserDefaults.standard
    private let shortcutKey = "BatteryTools.chargeLimitShortcut"
    private let warningKey = "BatteryTools.temperatureWarning"
    private let thermalWarningKey = "BatteryTools.thermalWarning"
    private let memoryWarningKey = "BatteryTools.memoryWarning"
    private var timer: Timer?
    private var hot = false
    private var low = false
    private var thermalHot = false
    private var memoryHot = false
    private(set) var telemetry: BatteryTelemetry?
    private(set) var memory: MemorySnapshot?
    private(set) var thermal = ThermalSnapshot.read()
    private(set) var chip: ChipTemperature?
    var onChange: (() -> Void)?

    var menuStyle: BatteryMenuStyle {
        get { BatteryMenuStyle(rawValue: defaults.integer(forKey: "BatteryTools.menuStyle")) ?? .off }
        set { defaults.set(newValue.rawValue, forKey: "BatteryTools.menuStyle"); onChange?() }
    }

    var colorful: Bool {
        get { defaults.bool(forKey: "BatteryTools.colorful") }
        set { defaults.set(newValue, forKey: "BatteryTools.colorful"); onChange?() }
    }

    var maximumTemperature: Int {
        get { (25...55).contains(defaults.integer(forKey: "BatteryTools.maximumTemperature"))
            ? defaults.integer(forKey: "BatteryTools.maximumTemperature") : 35 }
        set { defaults.set(min(55, max(25, newValue)), forKey: "BatteryTools.maximumTemperature"); sample() }
    }

    var lowWarning: Bool {
        get { defaults.bool(forKey: "BatteryTools.lowWarning") }
        set { defaults.set(newValue, forKey: "BatteryTools.lowWarning"); sample() }
    }

    var lowLimit: Int {
        get { (5...50).contains(defaults.integer(forKey: "BatteryTools.lowLimit"))
            ? defaults.integer(forKey: "BatteryTools.lowLimit") : 10 }
        set { defaults.set(min(50, max(5, newValue)), forKey: "BatteryTools.lowLimit"); sample() }
    }

    var thermalWarning: Bool {
        get { defaults.object(forKey: thermalWarningKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: thermalWarningKey); sample() }
    }

    var memoryWarning: Bool {
        get { defaults.object(forKey: memoryWarningKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: memoryWarningKey); sample() }
    }

    var memoryLimit: Int {
        get { (70...95).contains(defaults.integer(forKey: "BatteryTools.memoryLimit"))
            ? defaults.integer(forKey: "BatteryTools.memoryLimit") : 85 }
        set { defaults.set(min(95, max(70, newValue)), forKey: "BatteryTools.memoryLimit"); sample() }
    }

    var showSystemStatus: Bool {
        get { defaults.object(forKey: "BatteryTools.showSystemStatus") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "BatteryTools.showSystemStatus"); onChange?() }
    }
    private(set) var shortcutRunning = false
    private(set) var observedLimit: Int?

    override init() {
        super.init()
        sample()
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func populate(_ menu: NSMenu) {
        menu.autoenablesItems = false
        if let battery = telemetry {
            if let percent = battery.percent { add("电量 \(percent)%", to: menu).isEnabled = false }
            add(battery.charging ? "正在充电" : (battery.onPower ? "正在使用外接电源" : "正在使用电池"),
                to: menu).isEnabled = false
            if let time = battery.estimatedTime {
                let label = battery.charging ? "预计充满" : "预计剩余"
                add("\(label) \(time)", to: menu).isEnabled = false
            }
            let degrees = battery.temperature ?? chip?.battery
            let temperature = degrees.map { String(format: "电池温度 %.1f°C", $0) } ?? "电池温度不可用"
            add(temperature + (hot ? " · 高温提醒" : ""), to: menu).isEnabled = false
            if let cycles = battery.cycles { add("电池循环 \(cycles) 次", to: menu).isEnabled = false }
            menu.addItem(.separator())
            let warning = add("外接电源时提醒电池达到 \(maximumTemperature)°C", #selector(toggleWarning), to: menu)
            warning.state = temperatureWarningEnabled ? .on : .off
        } else {
            add("未检测到内置电池", to: menu).isEnabled = false
        }
        menu.addItem(.separator())
        if let chip {
            add(chip.detail, to: menu).isEnabled = false
        } else {
            add("芯片温度不可用", to: menu).isEnabled = false
        }
        add(thermal.detail, to: menu).isEnabled = false
        if let memory {
            add("内存占用 \(memory.label) · \(memory.percent)% · 压力\(memory.pressure)", to: menu).isEnabled = false
        } else {
            add("内存占用不可用", to: menu).isEnabled = false
        }
        let thermalItem = add("温控升高时提醒", #selector(toggleThermalWarning), to: menu)
        thermalItem.state = thermalWarning ? .on : .off
        let memoryItem = add("内存达到 \(memoryLimit)% 时提醒", #selector(toggleMemoryWarning), to: menu)
        memoryItem.state = memoryWarning ? .on : .off
        let statusItem = add("菜单栏显示温度和内存", #selector(toggleSystemStatus), to: menu)
        statusItem.state = showSystemStatus ? .on : .off

        add("打开系统电池设置", #selector(openBatterySettings), to: menu)
        if #available(macOS 26.4, *) {
            add("连接充电上限快捷指令…", #selector(configureShortcut), to: menu).isEnabled = !shortcutRunning
            if let observedLimit {
                add("快捷指令上次读回 \(observedLimit)%", to: menu).isEnabled = false
            }
            if let name = defaults.string(forKey: shortcutKey), !name.isEmpty {
                add("通过快捷指令设置充电上限…", #selector(setLimit), to: menu).isEnabled = !shortcutRunning
            }
        }
    }

    @discardableResult
    private func add(_ title: String, _ selector: Selector? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc func openBatterySettings() {
        let address = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!
        if !NSWorkspace.shared.open(address) { report("无法打开系统电池设置") }
    }

    var temperatureWarningEnabled: Bool { defaults.bool(forKey: warningKey) }
    var chargeShortcutName: String { defaults.string(forKey: shortcutKey) ?? "" }

    @objc private func toggleWarning() { setTemperatureWarning(!temperatureWarningEnabled) }
    @objc private func toggleThermalWarning() { thermalWarning.toggle() }
    @objc private func toggleMemoryWarning() { memoryWarning.toggle() }
    @objc private func toggleSystemStatus() { showSystemStatus.toggle() }

    func setTemperatureWarning(_ enabled: Bool) {
        defaults.set(enabled, forKey: warningKey)
        sample()
    }

    private func sample() {
        let latest = BatteryTelemetry.read()
        let latestMemory = MemorySnapshot.read()
        let latestThermal = ThermalSnapshot.read()
        let latestChip = HardwareTemperature.read()
        if telemetry != latest || memory != latestMemory || thermal != latestThermal || chip != latestChip {
            telemetry = latest
            memory = latestMemory
            thermal = latestThermal
            chip = latestChip
            onChange?()
        }
        if temperatureWarningEnabled, let latest, latest.onPower, let temperature = latest.temperature {
            if !hot && temperature >= Double(maximumTemperature) {
                hot = true
                NSSound.beep()
            } else if hot && temperature <= Double(maximumTemperature - 2) {
                hot = false
            }
        } else {
            hot = false
        }
        if lowWarning, let latest, !latest.onPower, let percent = latest.percent {
            if !low && percent <= lowLimit {
                low = true
                NSSound.beep()
            } else if percent >= lowLimit + 3 {
                low = false
            }
        } else {
            low = false
        }
        if thermalWarning, thermal.state == .serious || thermal.state == .critical {
            if !thermalHot { thermalHot = true; NSSound.beep() }
        } else if thermal.state == .nominal || thermal.state == .fair {
            thermalHot = false
        }
        if memoryWarning, let memory, memory.percent >= memoryLimit {
            if !memoryHot { memoryHot = true; NSSound.beep() }
        } else if let memory, memory.percent <= memoryLimit - 5 {
            memoryHot = false
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc func configureShortcut() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = defaults.string(forKey: shortcutKey) ?? ""
        field.placeholderString = "在「快捷指令」中创建的指令名称"
        let alert = NSAlert()
        alert.messageText = "连接 Apple 充电上限快捷指令"
        alert.informativeText = """
        在「快捷指令」中创建一条指令，将快捷指令输入转成数字，传给「设置电池充电上限」，最后用「获取电池充电上限」返回数字。
        输入该指令的名称后保存。留空可解除连接。
        """
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.hasPrefix("-") else { report("快捷指令名称不能以连字符开头"); return }
        defaults.set(name, forKey: shortcutKey)
        observedLimit = nil
    }

    @objc func setLimit() {
        guard !shortcutRunning, let name = defaults.string(forKey: shortcutKey),
              !name.isEmpty, !name.hasPrefix("-") else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        field.stringValue = String(observedLimit ?? 91)
        let alert = NSAlert()
        alert.messageText = "设置充电上限"
        alert.informativeText = "输入 80–100。kintool 将执行「\(name)」并显示 macOS 实际返回的上限。"
        alert.accessoryView = field
        alert.addButton(withTitle: "运行快捷指令")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let limit = ChargeLimitShortcut.parse(field.stringValue) else {
            report("请输入 80 到 100 的整数")
            return
        }
        shortcutRunning = true
        observedLimit = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ChargeLimitShortcut.run(name: name, limit: limit) }
            DispatchQueue.main.async {
                self.shortcutRunning = false
                switch result {
                case .success(let effective):
                    self.observedLimit = effective
                    self.report(effective == limit ? "已读回充电上限 \(effective)%"
                                : "请求 \(limit)%，macOS 返回 \(effective)%")
                case .failure(let error):
                    self.report("未能核对充电上限", error.localizedDescription)
                }
            }
        }
    }

    private func report(_ title: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

enum ChargeLimitShortcut {
    enum Failure: LocalizedError {
        case timedOut, processFailed, badOutput

        var errorDescription: String? {
            switch self {
            case .timedOut: "快捷指令未在 90 秒内完成。请到系统电池设置确认当前值。"
            case .processFailed: "快捷指令执行失败。请确认名称、授权和系统支持的上限。"
            case .badOutput: "快捷指令没有返回 80–100 的上限数值。请检查最后的读取动作，并到系统电池设置确认。"
            }
        }
    }

    static func parse(_ value: String) -> Int? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.last == "%" { text.removeLast() }
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)),
              (80...100).contains(value), value == value.rounded() else { return nil }
        return Int(value)
    }

    static func run(name: String, limit: Int,
                    executable: URL = URL(fileURLWithPath: "/usr/bin/shortcuts")) throws -> Int {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let input = directory.appendingPathComponent("limit.txt")
        let output = directory.appendingPathComponent("result.txt")
        try Data(String(limit).utf8).write(to: input)

        let runner = Process()
        runner.executableURL = executable
        runner.arguments = ["run", name, "--input-path", input.path, "--output-path", output.path,
                            "--output-type", "public.plain-text"]
        runner.standardInput = FileHandle.nullDevice
        runner.standardOutput = FileHandle.nullDevice
        runner.standardError = FileHandle.nullDevice
        let completed = DispatchSemaphore(value: 0)
        runner.terminationHandler = { _ in completed.signal() }
        try runner.run()
        guard completed.wait(timeout: .now() + 90) == .success else {
            if runner.isRunning { runner.terminate() }
            throw Failure.timedOut
        }
        guard runner.terminationReason == .exit, runner.terminationStatus == 0 else { throw Failure.processFailed }
        guard let reader = try? FileHandle(forReadingFrom: output) else { throw Failure.badOutput }
        defer { try? reader.close() }
        let data = try reader.read(upToCount: 64) ?? Data()
        guard data.count < 64, let text = String(data: data, encoding: .utf8), let result = parse(text) else {
            throw Failure.badOutput
        }
        return result
    }
}
