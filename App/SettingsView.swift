import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var page: Page = .home
    @State private var query = ""
    @State private var destination: String?
    @FocusState private var searching: Bool
    @AppStorage("favoriteSettings") private var favorites = SettingsTopic.defaultFavorites
    @AppStorage("Screenshot.shortcutAction") private var screenshotAction = ScreenshotAction.clipboard
    @AppStorage("Screenshot.hideSettings") private var hideSettingsForCapture = true
    @AppStorage("Video.frameRate") private var recordingFPS = 30
    @AppStorage("Video.cursor") private var recordingCursor = true
    @AppStorage("Video.shortcutAudio") private var recordingAudio = false
    @State private var fixedWidth = String(FixedScreenshotSize.load().width)
    @State private var fixedHeight = String(FixedScreenshotSize.load().height)

    enum Page: String, CaseIterable {
        case home = "常用"
        case general = "通用"
        case input = "鼠标与键盘"
        case files = "文件与剪贴板"
        case finder = "右键扩展管理"
        case pdf = "PDF 预览"
        case system = "系统工具"
        case battery = "电池与电源"
        case switches = "快捷开关"
        case images = "截图与贴图"
        case permissions = "权限"

        var icon: String {
            switch self {
            case .home: "star.fill"
            case .general: "gearshape"
            case .input: "keyboard"
            case .files: "folder"
            case .finder: "cursorarrow.click"
            case .pdf: "doc.richtext"
            case .system: "gearshape.2"
            case .battery: "battery.100percent"
            case .switches: "switch.2"
            case .images: "viewfinder"
            case .permissions: "lock.shield"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Label("kintool", systemImage: "slider.horizontal.3")
                    .font(.system(size: 21, weight: .semibold))
                    .padding(.horizontal, 11)
                    .padding(.top, 4)
                    .padding(.bottom, 9)
                searchField
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(Page.allCases, id: \.self) { item in
                            Button {
                                navigate(item)
                            } label: {
                                Label {
                                    Text(item.rawValue)
                                } icon: {
                                    Image(systemName: item.icon).frame(width: 20)
                                }
                                .font(.system(size: 13, weight: !hasQuery && page == item ? .semibold : .regular))
                                .foregroundStyle(!hasQuery && page == item ? Color.accentColor : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(!hasQuery && page == item ? Color.accentColor.opacity(0.13) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(!hasQuery && page == item ? .isSelected : [])
                        }
                    }
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("版本 \(version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 11)
                }
            }
            .padding(15)
            .frame(width: 175)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(.regularMaterial)
            Divider()
            detail
        }
        .frame(minWidth: 670, minHeight: 415)
        .onReceive(model.openTopic) { topic in
            navigate(topic.page, topic: topic.title)
        }
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    Text(hasQuery ? "搜索结果" : page.rawValue)
                        .font(.system(size: 26, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if destination != nil && !hasQuery {
                        Button("显示全部设置") { navigate(page) }
                    }
                }
                if hasQuery {
                    results
                } else {
                    switch page {
                    case .home: home
                    case .general: general
                    case .input: input
                    case .files: files
                    case .finder: finder
                    case .pdf: pdf
                    case .system: system
                    case .battery: battery
                    case .switches: switches
                    case .images: images
                    case .permissions: permissions
                    }
                }
            }
            .frame(maxWidth: 630, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
        }
        .id(hasQuery ? "search" : destination ?? page.rawValue)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("启动") {
                rows {
                    row("登录时打开 kintool", loginDetail) {
                        settingSwitch("登录时打开 kintool", model.state.login == .enabled || model.state.login == .requiresApproval,
                                      model.loginEnabled)
                    }
                    if model.state.login == .requiresApproval || !model.loginError.isEmpty {
                        Divider()
                        row(model.loginError.isEmpty ? "前往系统设置完成授权" : model.loginError) {
                            Button("登录项设置", action: model.openLoginItems)
                        }
                    }
                }
            }
            section("菜单快捷键") {
                rows {
                    row("用快捷键打开菜单", "适用于当前用户会话。") {
                        settingSwitch("用快捷键打开菜单", model.state.shortcutEnabled, model.enableShortcut)
                    }
                    Divider()
                    row("当前组合键", model.state.shortcutError.isEmpty ? nil : model.state.shortcutError) {
                        HStack(spacing: 10) {
                            Text(model.state.shortcut.label)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                            Button("录制…", action: model.recordShortcut)
                        }
                    }
                }
            }
            section("菜单栏") {
                rows {
                    row("整理状态图标", model.state.collapsed ? "已收起分隔线左侧图标" : "当前展开") {
                        Button(model.state.collapsed ? "展开" : "收起", action: model.toggleIcons)
                    }
                    Divider()
                    row("整条菜单栏自动隐藏") {
                        Button("系统设置…", action: model.openMenuBarSettings)
                    }
                }
            }
            section("kintool 菜单内容") {
                rows {
                    ForEach(Array(model.state.menuOrder.enumerated()), id: \.element) { index, section in
                        row(section.title) {
                            HStack(spacing: 7) {
                                Button { model.moveMenuSection(section, by: -1) } label: { Image(systemName: "chevron.up") }
                                    .accessibilityLabel("上移" + section.title)
                                    .disabled(index == 0)
                                Button { model.moveMenuSection(section, by: 1) } label: { Image(systemName: "chevron.down") }
                                    .accessibilityLabel("下移" + section.title)
                                    .disabled(index == model.state.menuOrder.count - 1)
                                settingSwitch("显示" + section.title, !model.state.hiddenMenuSections.contains(section)) {
                                    model.setMenuSection(section, shown: $0)
                                }
                            }
                        }
                        Divider()
                    }
                    row("录制时显示停止入口") {
                        Button("恢复默认", action: model.resetMenuSections)
                    }
                }
            }
        }
    }

    private var loginDetail: String {
        switch model.state.login {
        case .enabled: "已在 macOS 登录项中启用。"
        case .requiresApproval: "等待在 macOS 登录项中批准。"
        case .notRegistered, .notFound: "登录后手动打开 kintool。"
        @unknown default: "请在 macOS 登录项中检查当前状态。"
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("鼠标滚轮") {
                rows {
                    row("反转垂直滚动", "作用于离散滚轮。") {
                        settingSwitch("反转垂直滚动", model.state.reverse, model.reverse)
                    }
                    Divider()
                    row("滚动速度") {
                        Picker("滚动速度", selection: Binding(get: { model.state.scrollSpeed }, set: model.speed)) {
                            ForEach(1...3, id: \.self) { value in Text("×\(value)").tag(value) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 148)
                    }
                    if !model.state.scrollActive && (model.state.reverse || model.state.scrollSpeed != 1) {
                        Divider()
                        row("已保存设置，滚轮监听尚未启动") {
                            Button("检查权限…", action: model.retryWheel)
                        }
                    }
                }
            }
            section("Windows 键盘修饰键") { KeyboardMappingSettings(model: model) }
            section("输入法") {
                rows {
                    row("锁定当前输入法", "手动锁定优先于按应用切换。") {
                        settingSwitch("锁定当前输入法", model.state.inputLocked, model.lockInput)
                    }
                }
            }
            section("按应用记住输入法") { AppInputRuleSettings(model: model) }
        }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("剪贴板历史") {
                rows {
                    row("搜索和粘贴", "支持方向键选择、回车粘贴。缺少辅助功能授权时可复制。") {
                        Button("打开历史面板", action: model.openClipboardPanel)
                    }
                    if let shortcut = model.state.clipboardShortcut {
                        Divider()
                        row("打开历史的全局快捷键", shortcut.error.isEmpty ? shortcut.label : shortcut.error) {
                            HStack {
                                Button("录制…", action: model.recordClipboardShortcut)
                                    .accessibilityLabel("录制剪贴板历史快捷键")
                                settingSwitch("启用剪贴板历史快捷键", shortcut.enabled, model.enableClipboardShortcut)
                            }
                        }
                    }
                    if let shortcut = model.state.plainTextShortcut {
                        Divider()
                        row("粘贴为纯文本", shortcut.error.isEmpty
                            ? "\(shortcut.label) · 将当前剪贴板文字粘贴到前台应用，需辅助功能权限。" : shortcut.error) {
                            HStack {
                                Button("录制…", action: model.recordPlainTextShortcut)
                                    .accessibilityLabel("录制纯文本粘贴快捷键")
                                settingSwitch("启用纯文本粘贴快捷键", shortcut.enabled, model.enablePlainTextShortcut)
                            }
                        }
                    }
                    Divider()
                    row("记录并保存在本机", model.state.clipMessage ?? "支持文字、富文本和常见图片。") {
                        settingSwitch("记录剪贴板历史", model.state.clipRecording, model.recordClipboard)
                            .disabled(!model.state.clipCanRecord)
                    }
                    Divider()
                    row("暂停本次记录") {
                        settingSwitch("暂停本次记录", model.state.clipPaused, model.pauseClipboard)
                            .disabled(!model.state.clipRecording)
                    }
                }
            }
            section("剪贴板隐私与清理") {
                rows {
                    row("记录图片", "关闭后跳过带图片的剪贴板项。已有记录保持不变。") {
                        settingSwitch("记录图片", model.state.clipImages, model.recordImages)
                    }
                    Divider()
                    row("排除应用", "按前台应用和来源标记过滤。后台复制可能无法识别，处理敏感信息时可暂停记录。") {
                        Button("添加应用…", action: model.excludeClipboardApps)
                    }
                    ForEach(model.state.clipExclusions.keys.sorted(), id: \.self) { identifier in
                        Divider()
                        row(model.state.clipExclusions[identifier] ?? identifier, identifier) {
                            Button("移除") { model.allowClipboard(identifier) }
                                .accessibilityLabel("移除剪贴板例外 " + identifier)
                        }
                    }
                    Divider()
                    row("本地历史", "\(model.state.clipCount) 项 · \(FileSizeReport.formatted(Int64(model.state.clipBytes)))。普通记录不含置顶、分组与队列中的项目。") {
                        Menu("清理…") {
                            Button("清理普通记录（\(model.state.clipOrdinary)）…", action: model.clearOrdinaryClips)
                                .disabled(model.state.clipOrdinary == 0)
                            Divider()
                            Button("清空全部历史…", role: .destructive, action: model.clearAllClips)
                        }.disabled(model.state.clipCount == 0 && model.state.clipMessage == nil)
                    }
                }
            }
            section("文件暂存架") {
                rows {
                    row("暂存文件", "按分区暂存文件，可保留原位置或保存副本。") {
                        Button("显示或收起暂存架", action: model.toggleShelf)
                    }
                    Divider()
                    row("全局快捷键", model.state.shelfHotkeyError.isEmpty
                        ? model.state.shelfHotkeyLabel : model.state.shelfHotkeyError) {
                        settingSwitch("全局快捷键", model.state.shelfHotkey, model.shelfHotkey)
                    }
                    Divider()
                    row("靠近程序坞显示", "在指针所在显示器打开。") {
                        settingSwitch("靠近程序坞显示", model.state.shelfNearDock, model.shelfNearDock)
                    }
                    Divider()
                    row("拖拽时展开", "在程序坞一侧显示入口，把文件拖到「拖到暂存架」即可展开或直接放下。") {
                        settingSwitch("拖拽时展开暂存架", model.state.shelfDragTrigger, model.shelfDragTrigger)
                    }
                    Divider()
                    row("鼠标侧键打开",
                        model.state.shelfGesture && !model.state.shelfGestureActive ? "输入监控尚未连接。" : nil) {
                        settingSwitch("鼠标侧键打开", model.state.shelfGesture, model.shelfGesture)
                    }
                    Divider()
                    row("侧键位置") {
                        Picker("侧键位置", selection: Binding(get: { model.state.shelfButton }, set: model.shelfButton)) {
                            Text("按钮 4").tag(3)
                            Text("按钮 5").tag(4)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 148)
                        .disabled(!model.state.shelfGesture)
                    }
                }
            }
        }
    }

    private var finder: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("访达扩展") {
                rows {
                    row("系统扩展", model.state.finderEnabled ? "已启用" : "请先在系统设置中启用。") {
                        Button("管理系统扩展…", action: model.manageFinder)
                    }
                    Divider()
                    row("仅显示大小", "暂时隐藏 kintool 的其他右键操作，关闭后恢复原有选择。") {
                        settingSwitch("仅显示大小", model.state.finderMenu.sizeOnly) { model.setFinderOption(\.sizeOnly, $0) }
                    }
                    Divider()
                    row("右键空白处统计当前目录", "不自动统计整块磁盘。关闭后仍可右键选中的文件夹。") {
                        settingSwitch("右键空白处统计当前目录", model.state.finderMenu.backgroundSize) {
                            model.setFinderOption(\.backgroundSize, $0)
                        }.disabled(!model.state.finderMenu.shows(.showSize))
                    }
                    Divider()
                    row("自动包含外接磁盘", "加入已挂载的本地卷，跳过网络卷。也可在下方单独指定目录。") {
                        settingSwitch("自动包含外接磁盘", model.state.finderMenu.localVolumes) {
                            model.setFinderOption(\.localVolumes, $0)
                        }
                    }
                }
            }
            section("扩展目录") {
                finderFolders(model.state.finderMenu.watchedFolderPaths, watched: true)
            }
            section("常用目标文件夹") {
                finderFolders(model.state.favoriteFinderDestinations, watched: false)
            }
            section("文件操作") {
                finderCommands(FinderCommand.generalCommands)
            }
            section("压缩与解压") {
                finderCommands(FinderCommand.archiveCommands)
            }
        }
    }

    private func finderFolders(_ paths: [String], watched: Bool) -> some View {
        rows {
            row(watched ? "在这些目录使用 kintool 右键" : "复制或移动时优先列出",
                watched ? "已包含主文件夹。iCloud 同步的桌面、文稿及部分云盘可能不显示右键扩展，手动添加也可能无效。" : "目标离线或不存在时会从选择列表中略过。") {
                Button("添加文件夹…") { model.addFinderFolder(watched: watched) }
                    .accessibilityLabel(watched ? "添加访达扩展目录" : "添加常用目标文件夹")
            }
            ForEach(paths, id: \.self) { path in
                Divider()
                row(URL(fileURLWithPath: path).lastPathComponent, path) {
                    Button("移除") { model.removeFinderFolder(path, watched: watched) }
                        .accessibilityLabel("移除 " + path)
                }
            }
        }
    }

    private func finderCommands(_ commands: [FinderCommand]) -> some View {
        rows {
            ForEach(commands) { command in
                if command != commands.first { Divider() }
                let pdfOff = command == .previewPDF && !model.state.pdfPreviewEnabled
                row(command.title, command == .showSize ? "在一级菜单显示所选项目的总大小。大目录计算完成后，可再次右键查看。" : pdfOff ? "请先在「PDF 预览」页开启功能。" : nil) {
                    settingSwitch(command.title, model.state.finderMenu.shows(command)) {
                        model.setFinderCommand(command, enabled: $0)
                    }.disabled(pdfOff || model.state.finderMenu.sizeOnly)
                }
            }
        }
    }

    private var pdf: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("快速查看") {
                rows {
                    row("启用 PDF 预览") {
                        settingSwitch("启用 PDF 预览", model.state.pdfPreviewEnabled, model.togglePDFPreview)
                    }
                    Divider()
                    row("打开本地 PDF") {
                        Button("选择 PDF…", action: model.openPDFPreview).disabled(!model.state.pdfPreviewEnabled)
                    }
                }
            }
            section("全局快捷键") {
                rows {
                    row("用快捷键打开 PDF 预览",
                        "在访达中预览单个选中的 PDF，需要自动化权限。其他情况下打开文件选择器。") {
                        settingSwitch("用快捷键打开 PDF 预览", model.state.pdfShortcutEnabled, model.enablePDFShortcut)
                            .disabled(!model.state.pdfPreviewEnabled)
                    }
                    Divider()
                    row("当前组合键", model.state.pdfShortcutError.isEmpty ? nil : model.state.pdfShortcutError) {
                        Text(model.state.pdfShortcut.label).monospaced()
                        Button("录制…", action: model.recordPDFShortcut).disabled(!model.state.pdfPreviewEnabled)
                    }
                }
            }
        }
    }

    private var system: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("应用卸载") {
                rows {
                    row("卸载记录") {
                        Button("查看记录…", action: model.showUninstallHistory)
                    }
                }
            }
            dimmingSettings
        }
    }

    private var dimmingSettings: some View {
        section("专注与显示") {
            rows {
                row("调暗非焦点区域", model.state.dimmingPausedApp.map { "已为 \($0) 暂停" } ?? "切换窗口时，高亮当前窗口。") {
                    settingSwitch("调暗非焦点区域", model.state.dimming, model.dim)
                }
                Divider()
                row("调暗强度", "\(Int((model.state.dimmingStrength * 100).rounded()))%") {
                    Slider(value: Binding(get: { model.state.dimmingStrength }, set: model.dimmingStrength),
                           in: 0...1, step: 0.01) { Text("调暗强度") }
                        .labelsHidden()
                        .frame(width: 150)
                }
                Divider()
                row("调暗颜色") {
                    ColorPicker("调暗颜色", selection: Binding(
                        get: { Color(nsColor: model.state.dimmingColor) },
                        set: { model.dimmingColor(NSColor($0)) }
                    ), supportsOpacity: false).labelsHidden()
                }
                Divider()
                row("保留前台应用的其他窗口") {
                    settingSwitch("保留前台应用的其他窗口", model.state.dimmingAllAppWindows, model.dimmingAllWindows)
                }
                Divider()
                row("多屏调暗方式") {
                    Picker("多屏调暗方式", selection: Binding(
                        get: { model.state.dimmingDisplayMode }, set: model.dimmingDisplays
                    )) {
                        ForEach(DimmingDisplayMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }.labelsHidden()
                }
                Divider()
                row("调暗时淡入", "系统启用「减少动态效果」时立即显示。") {
                    settingSwitch("调暗时淡入", model.state.fadeInDimming, model.fadeInDimming)
                }
                if let shortcut = model.state.dimmingShortcut {
                    Divider()
                    row("全局快捷键", shortcut.error.isEmpty ? shortcut.label : shortcut.error) {
                        Button("录制…", action: model.recordDimmingShortcut)
                            .accessibilityLabel("录制聚焦调暗快捷键")
                        settingSwitch("启用聚焦调暗快捷键", shortcut.enabled, model.enableDimmingShortcut)
                    }
                }
                Divider()
                row("前台应用例外", "切到这些应用时暂停调暗，离开后自动恢复。") {
                    Button("添加应用…", action: model.chooseDimmingExceptions)
                }
                ForEach(model.state.dimmingExceptions.keys.sorted(), id: \.self) { identifier in
                    Divider()
                    row(model.state.dimmingExceptions[identifier] ?? identifier, identifier) {
                        Button("移除") { model.removeDimmingException(identifier) }
                            .accessibilityLabel("移除例外 " + identifier)
                    }
                }
            }
        }
    }

    private var battery: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("资源趋势") {
                TelemetryView(history: model.state.history)
            }
            batterySettings
        }
    }

    private var batterySettings: some View {
        section("状态与充电设置") {
            rows {
                if let battery = model.state.battery {
                    row("电池电量", battery.charging || !battery.onPower ? battery.source : "外接电源 · 当前未充电") {
                        Text(battery.percent.map { "\($0)%" } ?? "—").monospacedDigit()
                    }
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                        GridRow {
                            batteryMetric("当前容量", battery.currentCapacity.map { "\($0) mAh" })
                            batteryMetric("满充容量", battery.fullCapacity.map { "\($0) mAh" })
                        }
                        GridRow {
                            batteryMetric("设计容量", battery.designCapacity.map { "\($0) mAh" })
                            batteryMetric("循环次数", battery.cycles.map { "\($0) 次" })
                        }
                        GridRow {
                            batteryMetric("电池健康（按容量）", battery.health.map { "\($0)%" })
                            batteryMetric("温度", (battery.temperature ?? model.state.chip?.battery).map { String(format: "%.1f °C", $0) })
                        }
                        GridRow {
                            batteryMetric("电池净功率", battery.watts.map { String(format: "%+.1f W", $0) })
                            batteryMetric(battery.charging ? "预计充满" : "预计剩余", battery.estimatedTime)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("未检测到内置电池。")
                }
                Divider()
                row("芯片温度", model.state.chip.map { "来自 \($0.sensor)。显示芯片传感器的最高读数。" } ?? "当前读不到芯片温度传感器，仍可查看系统温控状态。") {
                    Text(model.state.chip.map { String(format: "%.1f °C", $0.hotspot) } ?? "—").monospacedDigit()
                }
                Divider()
                row("系统温控", model.state.thermal.detail) {
                    Text(model.state.thermal.title).monospacedDigit()
                }
                Divider()
                row("内存占用", model.state.memory.map { "\($0.label) · 压力\($0.pressure)" } ?? "当前无法读取") {
                    Text(model.state.memory.map { "\($0.percent)%" } ?? "—").monospacedDigit()
                }
                Divider()
                row("菜单栏监测", "录屏或录音时优先显示录制状态。") {
                    Picker("菜单栏监测", selection: Binding(get: { model.state.menuTelemetry }, set: model.menuTelemetry)) {
                        ForEach(MenuTelemetry.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                Divider()
                row("采样间隔", "同时影响曲线、菜单栏读数和提醒。") {
                    Picker("采样间隔", selection: Binding(get: { model.state.sampleInterval }, set: model.sampleInterval)) {
                        ForEach(SampleInterval.allCases) { Text("\($0.rawValue) 秒").tag($0) }
                    }.labelsHidden()
                }
                Divider()
                row("温控提醒", "系统进入偏高或严重状态时播放一次提示音。") {
                    settingSwitch("温控提醒", model.state.thermalWarning, model.warnThermal)
                }
                Divider()
                row("内存提醒", "占用回落 5 个百分点后重新待命。") {
                    Stepper("\(model.state.memoryLimit)%", value: Binding(
                        get: { model.state.memoryLimit }, set: model.memoryLimit), in: 70...95)
                    settingSwitch("内存提醒", model.state.memoryWarning, model.warnMemory)
                }
                Divider()
                row("菜单栏样式") {
                    Picker("菜单栏样式", selection: Binding(get: { model.state.batteryMenuStyle }, set: model.batteryMenuStyle)) {
                        ForEach(BatteryMenuStyle.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                Divider()
                row("彩色电池状态") {
                    settingSwitch("彩色电池状态", model.state.batteryColorful, model.batteryColorful)
                        .disabled(model.state.batteryMenuStyle == .off)
                }
                Divider()
                row("高温提醒", "连接外接电源时达到阈值播放提示音。") {
                    Stepper("\(model.state.batteryTemperatureLimit) °C", value: Binding(
                        get: { model.state.batteryTemperatureLimit }, set: model.batteryTemperatureLimit), in: 25...55)
                    settingSwitch("高温提醒", model.state.temperatureWarning, model.warnTemperature)
                }
                Divider()
                row("低电量提醒", "使用电池时达到下限播放提示音。") {
                    Stepper("\(model.state.batteryLowLimit)%", value: Binding(
                        get: { model.state.batteryLowLimit }, set: model.batteryLowLimit), in: 5...50)
                    settingSwitch("低电量提醒", model.state.batteryLowWarning, model.batteryLowWarning)
                }
                Divider()
                row("充电上限", model.state.batteryChargeLimit.map { "快捷指令上次读回 \($0)%" }
                    ?? "可在系统电池设置查看当前上限。") {
                    if #available(macOS 26.4, *) {
                        if !model.state.batteryShortcut.isEmpty {
                            Button("设置上限…", action: model.batterySetLimit).disabled(model.state.batteryShortcutRunning)
                        }
                        Button("连接快捷指令…", action: model.batteryConfigureShortcut).disabled(model.state.batteryShortcutRunning)
                    }
                    Button("系统电池设置…", action: model.openBatterySettings)
                }
            }
        }
    }

    private func batteryMetric(_ title: String, _ value: String?) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value ?? "—").monospacedDigit()
        }.frame(maxWidth: .infinity)
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("显示与唤醒") {
                rows {
                    row("防止系统闲置睡眠") {
                        Menu("限时…") {
                            ForEach([30, 60, 120], id: \.self) { minutes in
                                Button("\(minutes) 分钟") { model.timedAwake(minutes) }
                            }
                        }
                        settingSwitch("防止系统闲置睡眠", model.state.systemAwake, model.keepSystemAwake)
                    }
                    Divider()
                    row("保持屏幕常亮") {
                        settingSwitch("保持屏幕常亮", model.state.displayAwake, model.keepDisplayAwake)
                    }
                    Divider()
                    row("屏幕控制") {
                        Menu("操作…") {
                            Button("屏幕保护程序", action: model.activateScreenSaver)
                            Button("让显示器休眠", action: model.displaySleepNow)
                            Button("锁定屏幕", action: model.lockScreen)
                            Button("切换夜览", action: model.toggleNightShift)
                            Button("切换原彩显示", action: model.toggleTrueTone)
                            Button("屏幕清洁（60 秒）", action: model.cleanScreen)
                            Button(model.state.keyboardLocked ? "解锁键盘" : "锁定键盘（60 秒）…",
                                   action: model.toggleKeyboardLock)
                        }
                    }
                    Divider()
                    row("能耗模式", "分别设置电池和外接电源。") {
                        Button("更改…", action: model.chooseEnergyMode)
                    }
                    if let lid = model.state.lid {
                        Divider()
                        row("合盖状态", lid.title + "。" + lid.detail) { EmptyView() }
                    }
                    Divider()
                    row("显示分辨率", "更改后 15 秒内未确认会恢复。") {
                        Button("选择…", action: model.chooseResolution)
                    }
                }
            }
            section("界面与窗口") {
                rows {
                    row("深色模式") {
                        settingSwitch("深色模式", model.state.darkMode, model.setDarkMode)
                    }
                    Divider()
                    row("自动隐藏程序坞") {
                        settingSwitch("自动隐藏程序坞", model.state.dockHidden, model.setDockHidden)
                    }
                    Divider()
                    row("桌面与台前调度") {
                        Menu("切换…") {
                            Button("桌面图标", action: model.toggleDesktopIcons)
                            Button("桌面小组件", action: model.toggleDesktopWidgets)
                            Button("台前调度", action: model.toggleStageManager)
                        }
                    }
                    Divider()
                    row("其他应用窗口") {
                        Button(model.state.windowsHidden ? "恢复窗口" : "隐藏窗口", action: model.toggleWindows)
                    }
                    Divider()
                    row("免打扰", model.state.focusStatus.title) {
                        Button("快捷指令…", action: model.controlFocus)
                        Button("切换", action: model.toggleFocus)
                    }
                    if !model.state.accessibility || model.state.focusStatus == .unavailable {
                        row("免打扰权限", !model.state.accessibility ? "直接切换需要辅助功能。" :
                                "macOS 可能限制读取专注状态。") {
                            if !model.state.accessibility {
                                Button("辅助功能…") { model.openPermission("Privacy_Accessibility") }
                            }
                            if model.state.focusStatus == .unavailable {
                                Button("完全磁盘访问…") { model.openPermission("Privacy_AllFiles") }
                            }
                        }
                    }
                    Divider()
                    row("Finder 隐藏文件") {
                        Button("切换", action: model.toggleHiddenFiles)
                    }
                }
            }
            section("音频和文件") {
                rows {
                    row("当前麦克风静音", model.state.microphoneAvailable ? nil : "当前输入设备没有可写的静音或音量控制。") {
                        settingSwitch("当前麦克风静音", model.state.microphoneMuted, model.setMicrophoneMuted)
                            .disabled(!model.state.microphoneAvailable)
                    }
                    Divider()
                    row("系统剪贴板") {
                        Button("清空…", action: model.clearClipboard)
                    }
                    Divider()
                    row("外接磁盘") {
                        Button("推出…", action: model.ejectDisk)
                    }
                    Divider()
                    row("耳机与音乐") {
                        Button("连接耳机…", action: model.connectHeadphones)
                        Button("播放控制…", action: model.controlMusic)
                    }
                    Divider()
                    row("清理") {
                        Button("Xcode 缓存…", action: model.cleanXcode)
                        Button("废纸篓…", action: model.emptyTrash)
                    }
                }
            }
        }
    }

    private var fixedScreenshotSize: FixedScreenshotSize? {
        guard let width = Int(fixedWidth.trimmingCharacters(in: .whitespaces)),
              let height = Int(fixedHeight.trimmingCharacters(in: .whitespaces)) else { return nil }
        let size = FixedScreenshotSize(width: width, height: height)
        return size.isValid ? size : nil
    }

    private var windowScreenshotSettings: some View {
        section("固定尺寸与窗口截图") {
            rows {
                row("固定尺寸", "宽高按屏幕点计算，Retina 屏幕会输出更多像素。") {
                    TextField("宽度", text: $fixedWidth)
                        .accessibilityLabel("固定截图宽度")
                        .frame(width: 62)
                    Text("×")
                    TextField("高度", text: $fixedHeight)
                        .accessibilityLabel("固定截图高度")
                        .frame(width: 62)
                    Text("点")
                }
                Divider()
                row("固定尺寸截图", fixedScreenshotSize == nil ? "每边请输入 8 至 16384 的整数。" : nil) {
                    Button("截到剪贴板") {
                        fixedScreenshotSize?.save()
                        model.captureFixedRegion()
                    }
                    .disabled(fixedScreenshotSize == nil || model.state.captureActive)
                    Button("保存 PNG") {
                        fixedScreenshotSize?.save()
                        model.captureFixedRegion(toFile: true)
                    }
                    .disabled(fixedScreenshotSize == nil || model.state.captureActive)
                    Button("保存尺寸") { fixedScreenshotSize?.save() }
                        .disabled(fixedScreenshotSize == nil || model.state.captureActive)
                }
                Divider()
                row("光标下窗口", model.state.windowCapturePending ? "请将光标移到要截取的窗口。"
                    : "按钮延时 2 秒，快捷键立即截取。") {
                    if model.state.windowCapturePending {
                        Button("取消", action: model.cancelPointedWindow)
                    } else {
                        Button("截到剪贴板") { model.capturePointedWindow() }
                            .disabled(model.state.captureActive)
                        Button("保存 PNG") { model.capturePointedWindow(toFile: true) }
                            .disabled(model.state.captureActive)
                    }
                }
            }
        }
    }

    private var mediaSettings: some View {
        section("保存位置") {
            rows {
                ForEach(MediaDestination.allCases) { kind in
                    let custom = model.state.mediaFolders[kind]
                    let folder = custom ?? kind.defaultDirectory
                    if kind != .screenshot { Divider() }
                    row(kind.title, (folder.path as NSString).abbreviatingWithTildeInPath) {
                        Button("打开") { model.showMediaFolder(kind) }
                            .accessibilityLabel("打开" + kind.title + "文件夹")
                        Menu("更改…") {
                            Button("选择文件夹…") { model.chooseMediaFolder(kind) }
                            Button("恢复默认位置") { model.resetMediaFolder(kind) }.disabled(custom == nil)
                        }.accessibilityLabel("更改" + kind.title + "文件夹")
                        .disabled(model.state.captureActive || model.state.videoPhase.hasSession ||
                                  model.state.videoPhase.isSelecting || model.state.audioPhase != .idle)
                    }
                }
                Divider()
                row("截图快捷键的默认操作", "适用于区域、重复选区、固定尺寸和光标下窗口。") {
                    Picker("截图快捷键的默认操作", selection: $screenshotAction) {
                        ForEach(ScreenshotAction.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
            }
        }
    }

    private var images: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("区域截图") {
                rows {
                    row("截图前收起设置窗口", "用于区域、重截、长截图、延时截图和区域录屏。") {
                        Toggle("截图前收起设置窗口", isOn: $hideSettingsForCapture)
                            .toggleStyle(.switch).labelsHidden()
                    }
                    Divider()
                    row("框选区域") {
                        Button("截到剪贴板", action: model.captureRegion).disabled(model.state.captureActive)
                        Button("保存 PNG", action: model.saveRegion).disabled(model.state.captureActive)
                    }
                    Divider()
                    row("上次截图选区", model.state.hasScreenshotRegion ? nil : "完成一次区域截图后可复用。") {
                        Button("重截到剪贴板") { model.captureLastRegion() }
                            .disabled(!model.state.hasScreenshotRegion || model.state.captureActive)
                        Button("重截并保存") { model.captureLastRegion(toFile: true) }
                            .disabled(!model.state.hasScreenshotRegion || model.state.captureActive)
                    }
                }
            }
            mediaSettings
            windowScreenshotSettings
            section("滚动长截图") {
                rows {
                    if #available(macOS 15.2, *) {
                        let session = model.state.scrollingScreenshot
                        row("拼接滚动内容", session.message ?? "框选正文后缓慢向下滚动。可从菜单栏结束并预览。") {
                            if session.active {
                                Button("取消", action: model.cancelScrollingScreenshot)
                                Button("结束并预览", action: model.previewScrollingScreenshot)
                                    .disabled(!session.hasImage || session.finishing)
                            } else {
                                Button("开始框选…", action: model.beginScrollingScreenshot)
                                    .disabled(model.state.captureActive)
                            }
                        }
                    } else {
                        row("滚动长截图需要 macOS 15.2 或更新版本") { EmptyView() }
                    }
                }
            }
            section("截图与录屏快捷键") {
                rows {
                    ForEach(CaptureShortcut.allCases) { action in
                        if action != .screenshot { Divider() }
                        if let shortcut = model.state.captureShortcuts[action] {
                            let available = !action.requiresVideo || model.state.videoPhase != .unavailable
                            let detail = !available ? VideoPhase.unavailable.title
                                : (shortcut.error.isEmpty ? action.detail : shortcut.error)
                            row(action.title, detail) {
                                Text(shortcut.label).monospaced()
                                Button("录制…") { model.recordCaptureShortcut(action) }
                                    .accessibilityLabel("录制\(action.title)快捷键")
                                    .disabled(!available)
                                settingSwitch("启用\(action.title)快捷键", shortcut.enabled) {
                                    model.enableCaptureShortcut(action, $0)
                                }.disabled(!available)
                            }
                        }
                    }
                }
            }
            section("屏幕录制") {
                rows {
                    row(model.state.videoPhase.title, model.state.videoMessage) {
                        switch model.state.videoPhase {
                        case .idle:
                            Menu("开始录屏…") {
                                Button("屏幕或窗口") { model.beginVideo(false) }
                                Button("屏幕或窗口与系统音频") { model.beginVideo(true) }
                                Divider()
                                Button("区域画面") { model.beginVideo(false, region: true) }
                                Button("区域画面与系统音频") { model.beginVideo(true, region: true) }
                            }.disabled(model.state.captureActive)
                        case .recording, .starting:
                            Button("停止并保存", action: model.stopVideo)
                        case .selecting, .selectingRegion:
                            Button("取消选择", action: model.stopVideo)
                        default:
                            EmptyView()
                        }
                    }
                    if model.state.videoPhase != .unavailable {
                        Divider()
                        row("目标帧率", "实际帧率受设备性能和画面变化影响。") {
                            Picker("目标帧率", selection: $recordingFPS) {
                                ForEach(VideoPreferences.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                            }.labelsHidden().disabled(model.state.videoPhase != .idle)
                        }
                        Divider()
                        row("在视频中显示鼠标指针") {
                            Toggle("显示鼠标指针", isOn: $recordingCursor).labelsHidden()
                                .toggleStyle(.switch).controlSize(.small).disabled(model.state.videoPhase != .idle)
                        }
                        Divider()
                        row("快捷键录屏包含系统音频", "不包含麦克风。菜单中仍可单独选择音频。") {
                            Toggle("快捷键录屏包含系统音频", isOn: $recordingAudio).labelsHidden()
                                .toggleStyle(.switch).controlSize(.small).disabled(model.state.videoPhase != .idle)
                        }
                        Divider()
                        row("已保存的 MP4 文件") {
                            Button("在 Finder 中查看", action: model.showVideos)
                        }
                    }
                }
            }
            section("麦克风录音") {
                rows {
                    row(model.state.audioPhase.title, model.state.audioMessage ?? model.state.audioDuration) {
                        if model.state.audioPhase.canStop {
                            Button(model.state.audioPhase == .paused ? "继续" : "暂停", action: model.pauseAudioRecording)
                            Button("停止并保存", action: model.stopAudioRecording)
                        } else {
                            Button("开始录音", action: model.beginAudioRecording).disabled(model.state.audioPhase != .idle)
                        }
                    }
                    Divider()
                    row("本机 M4A 文件") {
                        Button("在 Finder 中查看", action: model.showAudioRecordings)
                    }
                }
            }
            section("截图标注与取色") {
                rows {
                    row("矩形、箭头、画笔、文字与取色") {
                        Menu("标注…") {
                            Button("选取屏幕区域", action: model.captureAnnotation)
                            Button("剪贴板图片", action: model.clipboardAnnotation)
                            Button("打开图片文件…", action: model.imageAnnotation)
                        }.disabled(model.state.captureActive)
                    }
                }
            }
            section("文字识别") {
                rows {
                    row("本机识别图片中的中英文", "识别结果可以选中或复制。") {
                        Menu("识别…") {
                            Button("选取屏幕区域", action: model.captureOCR)
                            Button("剪贴板图片", action: model.clipboardOCR)
                            Button("打开图片文件…", action: model.imageOCR)
                        }.disabled(model.state.captureActive)
                    }
                }
            }
            section("贴图") {
                rows {
                    row("将图片固定在其他窗口上方") {
                        Menu("添加…") {
                            Button("选取屏幕区域", action: model.capturePin)
                            Button("剪贴板图片", action: model.clipboardPin)
                        }.disabled(model.state.captureActive)
                    }
                    Divider()
                    row("贴图库", "关闭浮窗后仍可重新打开，图片保存在本机。") {
                        Button("贴图库…", action: model.showPinLibrary)
                        Button(model.state.pinsHidden ? "全部显示" : "全部隐藏", action: model.togglePins)
                            .disabled(!model.state.openPins)
                    }
                }
            }
            section("延时截图") {
                rows {
                    row("5 秒后截取主屏幕", "截图将存到指定的 PNG 文件夹。") {
                        Button("开始倒计时", action: model.delayedScreenshot).disabled(model.state.captureActive)
                    }
                }
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("隐私与扩展") {
                rows {
                    permission("辅助功能", "滚轮调整、窗口调暗和锁定键盘。",
                               model.state.accessibility, "Privacy_Accessibility")
                    Divider()
                    permission("输入监控", "监听鼠标侧键。", model.state.inputMonitoring, "Privacy_ListenEvent")
                    Divider()
                    permission("屏幕录制", "截图、截图 OCR 和屏幕录制。", model.state.screenRecording, "Privacy_ScreenCapture")
                    Divider()
                    permission("麦克风", "麦克风录音。", model.state.microphonePermission, "Privacy_Microphone")
                    Divider()
                    row("Finder 扩展", model.state.finderEnabled ? "已启用" : "待启用") {
                        Button("管理扩展…", action: model.manageFinder)
                    }
                }
            }
            section("功能检查") {
                rows {
                    row("滚轮监听", model.state.scrollActive ? "监听已启动" : "检查能否启动滚轮监听") {
                        Button("检查滚轮…", action: model.retryWheel)
                    }
                    Divider()
                    row("剪贴板原位粘贴", model.state.pasteAccess ? "系统允许发送粘贴按键" : "等待辅助功能授权") {
                        Button("检查粘贴权限…", action: model.checkPasteAccess)
                    }
                    Divider()
                    row("区域截图", "框选后打开标注预览，按 Esc 可取消。") {
                        Button("测试截图…", action: model.checkScreenCapture)
                            .disabled(model.state.captureActive)
                    }
                }
            }
            section("当前安装") {
                rows {
                    row("应用路径", model.runningAppPath) { EmptyView() }
                    Divider()
                    row("升级后授权失效", "如果系统设置仍列出旧版本，请移除旧条目，再添加上面路径中的应用。") {
                        EmptyView()
                    }
                }
            }
        }
    }

    private func permission(_ name: String, _ detail: String, _ allowed: Bool, _ pane: String) -> some View {
        row(name, detail) {
            HStack(spacing: 10) {
                Text(allowed ? "已允许" : "未允许")
                    .foregroundStyle(.secondary)
                Button(pane == "Privacy_Accessibility" && !allowed ? "申请权限…" : "打开设置…") { model.openPermission(pane) }
                    .accessibilityLabel("打开\(name)设置")
            }
        }
    }

    private func settingSwitch(_ name: String, _ enabled: Bool, _ action: @escaping (Bool) -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { enabled }, set: action))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }

    private func rows<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(_ title: String, _ detail: String? = nil,
                                    @ViewBuilder trailing: () -> Content) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.vertical, 10)
    }
}

private extension SettingsView {
    var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var saved: [String] { favorites.split(separator: "|").map(String.init) }

    func navigate(_ item: Page, topic: String? = nil) {
        searching = false
        query = ""
        destination = topic
        page = item
        model.willShow(item)
    }

    var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索功能", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit {
                    if hasQuery, let first = SettingsTopic.search(query).first {
                        navigate(first.page, topic: first.title)
                    }
                }
                .onExitCommand { query = ""; searching = false }
            if query.isEmpty {
                Button("⌘F") { searching = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("搜索功能")
                    .foregroundStyle(.secondary)
            } else {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.accessibilityLabel("清除搜索")
            }
        }
        .buttonStyle(.plain)
        .padding(7)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        .padding(.bottom, 8)
    }

    func star(_ title: String) -> some View {
        let marked = saved.contains(title)
        let label = (marked ? "取消收藏" : "收藏") + title
        return Button {
            let updated = marked ? saved.filter { $0 != title } : saved + [title]
            favorites = updated.joined(separator: "|")
        } label: {
            Image(systemName: marked ? "star.fill" : "star")
                .foregroundStyle(marked ? Color.orange : Color.secondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if destination == nil || destination == title {
            GroupBox(content: content) {
                HStack(spacing: 4) {
                    Text(title)
                    star(title)
                }
            }
        }
    }

    func topicList(_ topics: [SettingsTopic]) -> some View {
        GroupBox {
            VStack(spacing: 0) {
                ForEach(topics) { topic in
                    if topic.id != topics.first?.id { Divider() }
                    HStack {
                        Button { navigate(topic.page, topic: topic.title) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: topic.page.icon).frame(width: 22).foregroundStyle(Color.accentColor)
                                Text(topic.title).fontWeight(.medium)
                                if hasQuery, topic.id == topics.first?.id {
                                    Image(systemName: "return").foregroundStyle(.secondary)
                                        .accessibilityLabel("回车打开")
                                }
                                Spacer()
                                Text(topic.page.rawValue).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        star(topic.title)
                    }
                }
            }.padding(.horizontal, 6)
        }
    }

    @ViewBuilder var results: some View {
        let topics = SettingsTopic.search(query)
        if topics.isEmpty {
            Text("没有匹配的设置，试试「滚轮」「录屏」或「Dockside」。").foregroundStyle(.secondary)
        } else {
            topicList(topics)
        }
    }

    func tile(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 21)).foregroundStyle(Color.accentColor)
                Text(title).fontWeight(.medium)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var systemOverview: some View {
        let state = model.state
        return Button {
            navigate(.battery, topic: "资源趋势")
        } label: {
            HStack(spacing: 14) {
                if let percent = state.battery?.percent {
                    Label("\(percent)%", systemImage: state.battery?.charging == true
                          ? "battery.100percent.bolt" : "battery.\(min(4, (percent + 12) / 25) * 25)percent")
                        .help(state.battery?.source ?? "电池")
                        .accessibilityLabel("电量 \(percent)%")
                }
                Label(state.chip?.menuText ?? "温控" + state.thermal.title, systemImage: "thermometer.medium")
                    .help(state.chip?.detail ?? state.thermal.detail)
                if let memory = state.memory {
                    Label("内存 \(memory.percent)%", systemImage: "memorychip")
                        .help("\(memory.label) · 压力\(memory.pressure)")
                }
                Spacer(minLength: 0)
                Label("资源趋势", systemImage: "chart.xyaxis.line")
                    .foregroundStyle(Color.accentColor)
            }
            .font(.callout).monospacedDigit()
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看电池、温度和内存的趋势图")
    }

    var home: some View {
        VStack(alignment: .leading, spacing: 15) {
            systemOverview
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 9) {
                tile("区域截图", "viewfinder", model.captureRegion).disabled(model.state.captureActive)
                tile("截图识字", "text.viewfinder", model.captureOCR).disabled(model.state.captureActive)
                tile("图片标注", "pencil.tip.crop.circle", model.imageAnnotation)
                tile("剪贴板历史", "doc.on.clipboard", model.openClipboardPanel)
                tile("文件暂存架", "tray.full", model.openShelf)
                tile("PDF 预览", "doc.richtext") {
                    if model.state.pdfPreviewEnabled { model.openPDFPreview() } else { navigate(.pdf) }
                }
            }
            GroupBox {
                rows {
                    row("保持屏幕常亮") {
                        settingSwitch("保持屏幕常亮", model.state.displayAwake, model.keepDisplayAwake)
                    }
                    Divider()
                    row("聚焦调暗", model.state.dimmingPausedApp.map { "已为 " + $0 + " 暂停" }) {
                        settingSwitch("聚焦调暗", model.state.dimming, model.dim)
                    }
                    Divider()
                    row("锁定当前输入法") {
                        settingSwitch("锁定当前输入法", model.state.inputLocked, model.lockInput)
                    }
                }
            }
            let topics = SettingsTopic.favorites(in: favorites)
            if topics.isEmpty {
                Text("点击设置标题旁的星标，即可将它收藏到这里。").foregroundStyle(.secondary)
            } else {
                Text("我的收藏").font(.headline)
                topicList(topics)
            }
        }
    }
}
