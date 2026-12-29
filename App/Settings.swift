import AppKit
import ApplicationServices
import Carbon
import FinderSync
import ServiceManagement
import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor
final class SettingsController: NSWindowController, NSWindowDelegate {
    private let model: SettingsModel
    private var refreshTimer: Timer?
    enum ShortcutTarget: Equatable {
        case menu, pdf, clipboard, plainText, dimming, capture(CaptureShortcut)

        var title: String {
            switch self {
            case .menu: "菜单"
            case .pdf: "PDF 预览"
            case .clipboard: "剪贴板历史"
            case .plainText: "粘贴为纯文本"
            case .dimming: "聚焦调暗"
            case .capture(let action): action.title
            }
        }
    }

    private var recordingSheet: NSAlert?
    private var recordingTarget: ShortcutTarget?
    var isRecordingShortcut: Bool { recordingSheet != nil }
    private var eventMonitor: Any?

    init(toolkit: Toolkit) {
        model = SettingsModel(toolkit: toolkit)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "kintool 设置"
        window.minSize = NSSize(width: 690, height: 450)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        model.controller = self
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
        window.setContentSize(NSSize(width: 800, height: 620))
        window.center()
        window.setFrameAutosaveName("kintool.Settings")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func reveal(_ topic: SettingsTopic) {
        showWindow(nil)
        model.openTopic.send(topic)
    }

    override func showWindow(_ sender: Any?) {
        model.refresh()
        super.showWindow(sender)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.occlusionState.contains(.visible) == true,
                      self.window?.isMiniaturized == false else { return }
                self.model.refresh()
            }
        }
        timer.tolerance = 0.2
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func windowWillClose(_ notification: Notification) {
        if let window, let sheet = recordingSheet { window.endSheet(sheet.window, returnCode: .cancel) }
        stopMonitoringKeys()
        recordingSheet = nil
        recordingTarget = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }

    func recordShortcut(_ target: ShortcutTarget = .menu) {
        guard let window, recordingSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "录制\(target.title)快捷键"
        alert.informativeText = "请至少按住 ⌃、⌥ 或 ⌘ 中的一个，再按下主键。按 Esc 取消。"
        alert.addButton(withTitle: "取消")
        recordingSheet = alert
        recordingTarget = target
        alert.beginSheetModal(for: window) { [weak self] _ in
            self?.stopMonitoringKeys()
            self?.recordingSheet = nil
            self?.recordingTarget = nil
            self?.model.refresh()
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.receiveShortcutKey(event) ?? false }
            return consumed ? nil : event
        }
    }

    private func receiveShortcutKey(_ event: NSEvent) -> Bool {
        guard let current = recordingSheet, let target = recordingTarget, event.window === current.window else { return false }
        if event.isARepeat { return true }
        if event.keyCode == kVK_Escape, event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
            window?.endSheet(current.window, returnCode: .cancel)
        } else if let binding = MenuShortcut.from(event) {
            if let error = model.changeShortcut(binding, target: target) {
                current.informativeText = error
                NSSound.beep()
            } else {
                window?.endSheet(current.window, returnCode: .OK)
            }
        } else {
            current.informativeText = "请同时按下 ⌃、⌥ 或 ⌘ 和一个主键。按 Esc 取消。"
            NSSound.beep()
        }
        return true
    }

    func handleCurrentShortcutIfRecording(_ target: ShortcutTarget) -> Bool {
        guard let current = recordingSheet else { return false }
        guard target == recordingTarget else {
            current.informativeText = "这个组合键已用于 kintool 的其他功能，请选择其他组合键。"
            NSSound.beep()
            return true
        }
        window?.endSheet(current.window, returnCode: .OK)
        return true
    }

    private func stopMonitoringKeys() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    private weak var toolkit: Toolkit?
    private var visiblePage: SettingsView.Page = .home

    func willShow(_ page: SettingsView.Page) {
        visiblePage = page
        refresh()
    }

    weak var controller: SettingsController?
    let openTopic = PassthroughSubject<SettingsTopic, Never>()

    private func prepareCapture(_ action: @escaping @MainActor (Toolkit) -> Void) {
        guard let toolkit, !toolkit.captureActive, !toolkit.videoPhase.isSelecting else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            openPermission("Privacy_ScreenCapture")
            return
        }
        if UserDefaults.standard.object(forKey: "Screenshot.hideSettings") as? Bool == false {
            action(toolkit)
            refresh()
            return
        }
        controller?.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak toolkit] in
            if let toolkit { action(toolkit) }
        }
    }

    @Published private(set) var state = State()
    @Published private(set) var loginError = ""

    struct CaptureShortcutState: Equatable {
        let label: String
        let enabled: Bool
        let error: String

        @MainActor
        init(_ center: ShortcutCenter) {
            label = center.binding.label
            enabled = center.enabled
            error = center.errorMessage
        }
    }

    struct State: Equatable {
        var login: SMAppService.Status = .notRegistered
        var shortcut = MenuShortcut.standard
        var shortcutEnabled = false
        var shortcutError = ""
        var accessibility = false
        var pasteAccess = false
        var inputMonitoring = false
        var screenRecording = false
        var finderEnabled = false
        var pdfPreviewEnabled = true
        var pdfShortcut = MenuShortcut.standard
        var pdfShortcutEnabled = false
        var pdfShortcutError = ""
        var finderMenu = FinderMenuPreferences()
        var favoriteFinderDestinations: [String] = []
        var reverse = false
        var scrollSpeed = 1
        var scrollActive = false
        var collapsed = false
        var menuOrder = MenuSection.allCases
        var hiddenMenuSections: Set<MenuSection> = []
        var clipboardShortcut: CaptureShortcutState?
        var plainTextShortcut: CaptureShortcutState?
        var clipRecording = false
        var clipPaused = false
        var clipCanRecord = true
        var clipImages = true
        var clipExclusions: [String: String] = [:]
        var clipCount = 0
        var clipOrdinary = 0
        var clipBytes = 0
        var clipMessage: String?
        var shelfHotkey = false
        var shelfHotkeyLabel = ""
        var shelfHotkeyError = ""
        var shelfNearDock = false
        var shelfDragTrigger = false
        var shelfGesture = false
        var shelfButton = 3
        var shelfGestureActive = false
        var dimming = false
        var dimmingPausedApp: String?
        var dimmingExceptions: [String: String] = [:]
        var fadeInDimming = false
        var dimmingShortcut: CaptureShortcutState?
        var dimmingStrength = 0.42
        var dimmingColor = NSColor.black
        var dimmingAllAppWindows = false
        var dimmingDisplayMode = DimmingDisplayMode.dimOtherDisplays
        var inputLocked = false
        var inputRules: [AppInputRule] = []
        var systemAwake = false
        var displayAwake = false
        var darkMode = false
        var dockHidden = false
        var microphoneAvailable = false
        var microphoneMuted = false
        var windowsHidden = false
        var focusStatus: FocusStatus = .unavailable
        var lid: LidSleepStatus?
        var keyboardLocked = false
        var battery: BatteryTelemetry?
        var batteryMenuStyle = BatteryMenuStyle.off
        var batteryColorful = false
        var batteryTemperatureLimit = 35
        var batteryLowLimit = 10
        var batteryLowWarning = false
        var batteryShortcut = ""
        var batteryChargeLimit: Int?
        var batteryShortcutRunning = false
        var temperatureWarning = false
        var thermal = ThermalSnapshot.read()
        var chip: ChipTemperature?
        var thermalWarning = true
        var memory: MemorySnapshot?
        var memoryWarning = true
        var memoryLimit = 85
        var menuTelemetry = MenuTelemetry.both
        var sampleInterval = SampleInterval.normal
        var history = TelemetryHistory()
        var captureShortcuts: [CaptureShortcut: CaptureShortcutState] = [:]
        var mediaFolders: [MediaDestination: URL] = [:]
        var captureActive = false
        var hasScreenshotRegion = false
        var windowCapturePending = false
        var scrollingScreenshot = ScrollingScreenshotState()
        var microphonePermission = false
        var audioPhase: AudioRecording.Phase = .idle
        var audioDuration: String?
        var audioMessage: String?
        var videoPhase: VideoPhase = .unavailable
        var videoMessage: String?
        var openPins = false
        var pinsHidden = false
    }

    init(toolkit: Toolkit) { self.toolkit = toolkit }

    func refresh() {
        guard let toolkit else { return }
        // System and device queries can involve XPC. Read them only where displayed.
        let login = visiblePage == .general ? SMAppService.mainApp.status : state.login
        let permissions = visiblePage == .permissions
        let showsSwitches = visiblePage == .switches
        let switches = toolkit.systemTools.quickSwitches
        let battery = toolkit.systemTools.power
        let mic = showsSwitches ? switches.microphoneStatus : (available: state.microphoneAvailable, muted: state.microphoneMuted)
        let actual = State(
            login: login, shortcut: toolkit.shortcuts.binding,
            shortcutEnabled: toolkit.shortcuts.enabled, shortcutError: toolkit.shortcuts.errorMessage,
            accessibility: permissions || showsSwitches ? AXIsProcessTrusted() : state.accessibility,
            pasteAccess: permissions ? CGPreflightPostEventAccess() : state.pasteAccess,
            inputMonitoring: permissions ? CGPreflightListenEventAccess() : state.inputMonitoring,
            screenRecording: permissions ? CGPreflightScreenCaptureAccess() : state.screenRecording,
            finderEnabled: permissions || visiblePage == .finder ? FIFinderSyncController.isExtensionEnabled : state.finderEnabled,
            pdfPreviewEnabled: toolkit.pdfPreviewEnabled, pdfShortcut: toolkit.pdfShortcut.binding,
            pdfShortcutEnabled: toolkit.pdfShortcut.enabled, pdfShortcutError: toolkit.pdfShortcut.errorMessage,
            finderMenu: toolkit.finderMenuPreferences, favoriteFinderDestinations: toolkit.favoriteFinderDestinations,
            reverse: toolkit.scrollReversed, scrollSpeed: toolkit.scrollSpeed, scrollActive: toolkit.scrollActive,
            collapsed: toolkit.iconsCollapsed, menuOrder: toolkit.menuOrder,
            hiddenMenuSections: toolkit.hiddenMenuSections, clipboardShortcut: CaptureShortcutState(toolkit.clipboardShortcut),
            plainTextShortcut: CaptureShortcutState(toolkit.plainTextShortcut),
            clipRecording: toolkit.clipboardArchives.recording,
            clipPaused: toolkit.clipboardArchives.recordingPaused, clipCanRecord: toolkit.clipboardArchives.canRecord,
            clipImages: toolkit.clipboardArchives.includeImages,
            clipExclusions: toolkit.clipboardArchives.excludedApps,
            clipCount: toolkit.clipboardArchives.entryCount,
            clipOrdinary: toolkit.clipboardArchives.ordinaryCount,
            clipBytes: toolkit.clipboardArchives.historyBytes,
            clipMessage: toolkit.clipboardArchives.recordingMessage,
            shelfHotkey: toolkit.shelfShortcut.enabled, shelfHotkeyLabel: toolkit.shelfShortcut.binding.label,
            shelfHotkeyError: toolkit.shelfShortcut.errorMessage, shelfNearDock: toolkit.workflows.shelfNearDock,
            shelfDragTrigger: toolkit.workflows.shelfDragTrigger, shelfGesture: toolkit.workflows.gestureEnabled, shelfButton: toolkit.workflows.gestureButton,
            shelfGestureActive: toolkit.workflows.gestureActive,
            dimming: toolkit.systemTools.dimmingEnabled, dimmingPausedApp: toolkit.systemTools.dimmingPausedApp,
            dimmingExceptions: toolkit.systemTools.dimmingExceptions, fadeInDimming: toolkit.systemTools.fadeInDimming,
            dimmingShortcut: CaptureShortcutState(toolkit.dimmingShortcut),
            dimmingStrength: toolkit.systemTools.dimmingStrength, dimmingColor: toolkit.systemTools.dimmingColor,
            dimmingAllAppWindows: toolkit.systemTools.dimmingAllAppWindows,
            dimmingDisplayMode: toolkit.systemTools.dimmingDisplayMode, inputLocked: toolkit.systemTools.inputLocked,
            inputRules: toolkit.systemTools.inputRules,
            systemAwake: switches.systemAwake, displayAwake: switches.displayAwake,
            darkMode: showsSwitches ? switches.darkMode : state.darkMode,
            dockHidden: showsSwitches ? switches.dockHidden : state.dockHidden,
            microphoneAvailable: mic.available, microphoneMuted: mic.muted,
            windowsHidden: switches.windowsHidden, focusStatus: showsSwitches ? FocusStatus.read() : state.focusStatus,
            lid: showsSwitches ? LidSleepStatus.read() : state.lid, keyboardLocked: switches.keyboardLocked,
            battery: battery.telemetry, batteryMenuStyle: battery.menuStyle, batteryColorful: battery.colorful,
            batteryTemperatureLimit: battery.maximumTemperature, batteryLowLimit: battery.lowLimit,
            batteryLowWarning: battery.lowWarning, batteryShortcut: battery.chargeShortcutName,
            batteryChargeLimit: battery.observedLimit, batteryShortcutRunning: battery.shortcutRunning,
            temperatureWarning: battery.temperatureWarningEnabled,
            thermal: battery.thermal, chip: battery.chip, thermalWarning: battery.thermalWarning,
            memory: battery.memory, memoryWarning: battery.memoryWarning,
            memoryLimit: battery.memoryLimit, menuTelemetry: battery.menuTelemetry,
            sampleInterval: battery.sampleInterval, history: visiblePage == .battery ? battery.history : state.history,
            captureShortcuts: toolkit.captureShortcuts.mapValues(CaptureShortcutState.init),
            mediaFolders: Dictionary(uniqueKeysWithValues: MediaDestination.allCases.compactMap { kind in
                kind.customFolder().map { (kind, $0) }
            }),
            captureActive: toolkit.captureActive || toolkit.videoPhase.isSelecting,
            hasScreenshotRegion: toolkit.lastScreenshotRegion != nil, windowCapturePending: toolkit.windowCaptureDelay != nil,
            scrollingScreenshot: toolkit.scrollingScreenshot.state,
            microphonePermission: permissions ? AudioRecording.microphoneAllowed : state.microphonePermission,
            audioPhase: toolkit.audio.phase, audioDuration: toolkit.audio.duration,
            audioMessage: toolkit.audio.message, videoPhase: toolkit.videoPhase,
            videoMessage: toolkit.videoMessage, openPins: toolkit.pins.hasOpenPins,
            pinsHidden: toolkit.pins.areHidden
        )
        if state != actual { state = actual }
    }

    func loginEnabled(_ enabled: Bool) {
        loginError = ""
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            if SMAppService.mainApp.status != .requiresApproval || !enabled { loginError = error.localizedDescription }
        }
        refresh()
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
    func enableShortcut(_ enabled: Bool) { toolkit?.shortcuts.setEnabled(enabled); refresh() }
    func changeShortcut(_ candidate: MenuShortcut, target: SettingsController.ShortcutTarget) -> String? {
        guard let toolkit else { return "快捷键设置不可用。" }
        let center: ShortcutCenter?
        switch target {
        case .menu: center = toolkit.shortcuts
        case .pdf: center = toolkit.pdfShortcut
        case .clipboard: center = toolkit.clipboardShortcut
        case .plainText: center = toolkit.plainTextShortcut
        case .dimming: center = toolkit.dimmingShortcut
        case .capture(let action): center = toolkit.captureShortcuts[action]
        }
        guard let center else { return "快捷键设置不可用。" }
        let updated = center.updateBinding(candidate)
        refresh()
        return updated ? nil : center.errorMessage
    }

    func enableCaptureShortcut(_ action: CaptureShortcut, _ enabled: Bool) {
        toolkit?.captureShortcuts[action]?.setEnabled(enabled)
        refresh()
    }

    func recordCaptureShortcut(_ action: CaptureShortcut) { controller?.recordShortcut(.capture(action)) }
    func recordShortcut() { controller?.recordShortcut() }
    func recordClipboardShortcut() { controller?.recordShortcut(.clipboard) }
    func enableClipboardShortcut(_ enabled: Bool) { toolkit?.clipboardShortcut.setEnabled(enabled); refresh() }
    func recordPlainTextShortcut() { controller?.recordShortcut(.plainText) }
    func enablePlainTextShortcut(_ enabled: Bool) { toolkit?.plainTextShortcut.setEnabled(enabled); refresh() }
    func openClipboardPanel() { toolkit?.clipboardArchives.openHistoryPanel() }
    func setMenuSection(_ section: MenuSection, shown: Bool) { toolkit?.setMenuSection(section, shown: shown); refresh() }
    func moveMenuSection(_ section: MenuSection, by offset: Int) { toolkit?.moveMenuSection(section, by: offset); refresh() }
    func resetMenuSections() { toolkit?.resetMenuSections(); refresh() }
    var runningAppPath: String { Bundle.main.bundlePath }

    func checkPasteAccess() {
        let allowed = CGPreflightPostEventAccess()
        toolkit?.showMessage(allowed ? "系统允许原位粘贴" : "原位粘贴需要辅助功能权限",
                             allowed ? "可以在目标应用中打开剪贴板历史并粘贴选中的记录。"
                                : "请在系统设置中允许当前运行的 kintool。剪贴板历史仍可用于复制。")
        refresh()
    }

    func checkScreenCapture() {
        guard let toolkit else { return }
        if CGPreflightScreenCaptureAccess() {
            toolkit.startScreenshot(mode: "region", destination: "annotate")
        } else {
            openPermission("Privacy_ScreenCapture")
        }
        refresh()
    }

    func reverse(_ reverse: Bool) {
        if let toolkit { toolkit.setScrollConfiguration(reverse: reverse, speed: toolkit.scrollSpeed) }
        refresh()
    }

    func speed(_ speed: Int) {
        if let toolkit { toolkit.setScrollConfiguration(reverse: toolkit.scrollReversed, speed: speed) }
        refresh()
    }
    func togglePDFPreview(_ enabled: Bool) { toolkit?.setPDFPreviewEnabled(enabled); refresh() }
    func enablePDFShortcut(_ enabled: Bool) { toolkit?.pdfShortcut.setEnabled(enabled); refresh() }
    func recordPDFShortcut() { controller?.recordShortcut(.pdf) }
    func openPDFPreview() { toolkit?.openPDFPreview() }

    func addFinderFolder(watched: Bool) { toolkit?.addFinderFolder(watched: watched); refresh() }
    func removeFinderFolder(_ path: String, watched: Bool) { toolkit?.removeFinderFolder(path, watched: watched); refresh() }

    func setFinderOption(_ option: WritableKeyPath<FinderMenuPreferences, Bool>, _ enabled: Bool) {
        guard let toolkit else { return }
        var preferences = toolkit.finderMenuPreferences
        preferences[keyPath: option] = enabled
        toolkit.saveFinderMenuPreferences(preferences)
        refresh()
    }

    func setFinderCommand(_ command: FinderCommand, enabled: Bool) {
        guard let toolkit else { return }
        var preferences = toolkit.finderMenuPreferences
        preferences.setEnabled(enabled, for: command)
        toolkit.saveFinderMenuPreferences(preferences)
        refresh()
    }

    func mappingKeyboards() -> [MappingKeyboard] { toolkit?.keyboardMapping.keyboards() ?? [] }
    func currentKeyboardChoices(_ device: UInt64) -> [KeyboardModifier: KeyboardModifier] {
        toolkit?.keyboardMapping.currentChoices(for: device) ?? [:]
    }
    func remembersKeyboardMapping(_ device: UInt64) -> Bool { toolkit?.keyboardMapping.remembers(device) ?? false }
    func applyKeyboardMapping(_ keys: [KeyboardModifier: KeyboardModifier], to device: UInt64, remember: Bool) -> String {
        toolkit?.keyboardMapping.apply(keys, to: device, remember: remember) ?? "kintool 未运行。"
    }
    func restoreKeyboardMapping(_ device: UInt64) -> String {
        toolkit?.keyboardMapping.restore(device) ?? "kintool 未运行。"
    }
    func keyboardInputSources() -> [KeyboardInputSource] { toolkit?.systemTools.keyboardInputSources() ?? [] }
    func chooseInputRuleApp(sourceID: String) { toolkit?.systemTools.chooseInputRuleApp(sourceID: sourceID); refresh() }
    func changeInputRule(_ id: String, sourceID: String) { toolkit?.systemTools.changeInputRule(id, sourceID: sourceID); refresh() }
    func removeInputRule(_ id: String) { toolkit?.systemTools.removeInputRule(id); refresh() }
    func retryWheel() { toolkit?.checkScrollPermission(); refresh() }
    func toggleIcons() { toolkit?.toggleIcons(); refresh() }
    func openMenuBarSettings() { toolkit?.openMenuBarSettings() }
    func recordImages(_ enabled: Bool) { toolkit?.clipboardArchives.setIncludeImages(enabled); refresh() }
    func clearOrdinaryClips() { toolkit?.clipboardArchives.clearOrdinary(); refresh() }
    func clearAllClips() { toolkit?.clipboardArchives.clearHistory(); refresh() }

    func excludeClipboardApps() {
        let panel = NSOpenPanel()
        panel.title = "选择不记录剪贴板的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.prompt = "排除"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            toolkit?.clipboardArchives.setExcludedApp(id, name: url.deletingPathExtension().lastPathComponent)
        }
        refresh()
    }

    func allowClipboard(_ identifier: String) {
        toolkit?.clipboardArchives.setExcludedApp(identifier, name: nil)
        refresh()
    }

    func recordClipboard(_ enabled: Bool) { toolkit?.clipboardArchives.setRecording(enabled); refresh() }
    func pauseClipboard(_ paused: Bool) { toolkit?.clipboardArchives.setPaused(paused); refresh() }
    func shelfHotkey(_ enabled: Bool) { toolkit?.shelfShortcut.setEnabled(enabled); refresh() }
    func shelfDragTrigger(_ enabled: Bool) { toolkit?.workflows.shelfDragTrigger = enabled; refresh() }
    func shelfNearDock(_ enabled: Bool) { toolkit?.workflows.shelfNearDock = enabled; refresh() }
    func toggleShelf() { toolkit?.workflows.toggleShelf() }
    func shelfGesture(_ enabled: Bool) { toolkit?.workflows.setGestureEnabled(enabled); refresh() }
    func shelfButton(_ button: Int) { toolkit?.workflows.setGestureButton(button); refresh() }
    func openShelf() { toolkit?.workflows.openShelf() }
    func showUninstallHistory() { toolkit?.systemTools.showUninstallHistory() }
    func recordDimmingShortcut() { controller?.recordShortcut(.dimming) }
    func enableDimmingShortcut(_ enabled: Bool) { toolkit?.dimmingShortcut.setEnabled(enabled); refresh() }
    func chooseDimmingExceptions() { toolkit?.systemTools.chooseDimmingExceptions(); refresh() }
    func removeDimmingException(_ identifier: String) { toolkit?.systemTools.removeDimmingException(identifier); refresh() }
    func fadeInDimming(_ enabled: Bool) { toolkit?.systemTools.fadeInDimming = enabled; refresh() }
    func dim(_ enabled: Bool) { toolkit?.systemTools.setDimming(enabled); refresh() }
    func dimmingColor(_ color: NSColor) { toolkit?.systemTools.dimmingColor = color; refresh() }
    func dimmingStrength(_ strength: Double) { toolkit?.systemTools.dimmingStrength = strength; refresh() }
    func dimmingAllWindows(_ enabled: Bool) { toolkit?.systemTools.dimmingAllAppWindows = enabled; refresh() }
    func dimmingDisplays(_ mode: DimmingDisplayMode) { toolkit?.systemTools.dimmingDisplayMode = mode; refresh() }
    func lockInput(_ enabled: Bool) { toolkit?.systemTools.setInputLock(enabled); refresh() }
    func keepSystemAwake(_ enabled: Bool) { toolkit?.systemTools.quickSwitches.setSystemAwake(enabled); refresh() }
    func keepDisplayAwake(_ enabled: Bool) { toolkit?.systemTools.quickSwitches.setDisplayAwake(enabled); refresh() }
    private var switches: QuickSwitches? { toolkit?.systemTools.quickSwitches }

    func timedAwake(_ minutes: Int) { switches?.timedAwake(minutes); refresh() }
    func activateScreenSaver() { switches?.startScreenSaver() }
    func displaySleepNow() { switches?.sleepDisplay() }
    func lockScreen() { switches?.lockScreen() }
    func cleanScreen() { switches?.cleanScreen() }
    func toggleKeyboardLock() { switches?.toggleKeyboardLock(); refresh() }
    func setDarkMode(_ enabled: Bool) { switches?.setDarkMode(enabled); refresh() }
    func setDockHidden(_ enabled: Bool) { switches?.setDockHidden(enabled); refresh() }
    func chooseResolution() { switches?.chooseResolution() }
    func toggleHiddenFiles() { switches?.toggleHiddenFiles() }
    func toggleWindows() { switches?.toggleWindows(); refresh() }
    func setMicrophoneMuted(_ muted: Bool) { switches?.setMicrophoneMuted(muted); refresh() }
    func clearClipboard() { switches?.clearClipboard() }
    func ejectDisk() { switches?.ejectDisk() }
    func connectHeadphones() { switches?.openHeadphones() }
    func controlMusic() { switches?.playMusic() }
    func cleanXcode() { switches?.cleanXcode() }
    func emptyTrash() { switches?.emptyTrash() }
    func toggleNightShift() { switches?.toggleNightShift() }
    func toggleTrueTone() { switches?.toggleTrueTone() }
    func toggleDesktopIcons() { switches?.toggleDesktopIcons() }
    func toggleDesktopWidgets() { switches?.toggleDesktopWidgets() }
    func toggleStageManager() { switches?.toggleStageManager() }
    func chooseEnergyMode() { switches?.chooseEnergyMode() }
    func toggleFocus() { switches?.toggleFocus() }
    func controlFocus() { switches?.controlFocus() }

    private var batteryTools: BatteryTools? { toolkit?.systemTools.power }

    func batteryMenuStyle(_ style: BatteryMenuStyle) { batteryTools?.menuStyle = style; refresh() }
    func batteryColorful(_ enabled: Bool) { batteryTools?.colorful = enabled; refresh() }
    func batteryTemperatureLimit(_ degrees: Int) { batteryTools?.maximumTemperature = degrees; refresh() }
    func batteryLowLimit(_ percent: Int) { batteryTools?.lowLimit = percent; refresh() }
    func batteryLowWarning(_ enabled: Bool) { batteryTools?.lowWarning = enabled; refresh() }
    func batteryConfigureShortcut() { batteryTools?.configureShortcut(); refresh() }
    func batterySetLimit() { batteryTools?.setLimit(); refresh() }
    func openBatterySettings() { batteryTools?.openBatterySettings() }
    func warnTemperature(_ enabled: Bool) { toolkit?.systemTools.power.setTemperatureWarning(enabled); refresh() }
    func warnThermal(_ enabled: Bool) { batteryTools?.thermalWarning = enabled; refresh() }
    func warnMemory(_ enabled: Bool) { batteryTools?.memoryWarning = enabled; refresh() }
    func memoryLimit(_ percent: Int) { batteryTools?.memoryLimit = percent; refresh() }
    func menuTelemetry(_ mode: MenuTelemetry) { batteryTools?.menuTelemetry = mode; refresh() }
    func sampleInterval(_ interval: SampleInterval) { batteryTools?.sampleInterval = interval; refresh() }

    func chooseMediaFolder(_ kind: MediaDestination) {
        let panel = NSOpenPanel()
        panel.title = "选择" + kind.title + "保存位置"
        panel.prompt = "选择文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = kind.customFolder() ?? kind.defaultDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try kind.choose(url) }
        catch { toolkit?.showMessage("无法设置保存位置", error.localizedDescription) }
        refresh()
    }

    func resetMediaFolder(_ kind: MediaDestination) {
        try? kind.choose(nil)
        refresh()
    }

    func showMediaFolder(_ kind: MediaDestination) {
        do {
            let folder = try kind.directory()
            if !NSWorkspace.shared.open(folder) { throw CocoaError(.fileReadUnknown) }
        } catch { toolkit?.showMessage("无法打开保存位置", error.localizedDescription) }
    }

    func beginVideo(_ systemAudio: Bool, region: Bool = false) {
        if region {
            prepareCapture { $0.startVideo(systemAudio: systemAudio, region: true) }
        } else {
            // The system picker supports capture without a blanket screen grant.
            toolkit?.startVideo(systemAudio: systemAudio)
            refresh()
        }
    }
    func stopVideo() { toolkit?.stopVideo(); refresh() }
    func showVideos() { toolkit?.revealVideo(); refresh() }

    func beginAudioRecording() { toolkit?.audio.start(); refresh() }
    func pauseAudioRecording() { toolkit?.audio.pauseOrResume(); refresh() }
    func stopAudioRecording() { toolkit?.audio.stop(); refresh() }
    func showAudioRecordings() { toolkit?.audio.reveal(); refresh() }

    func openPermission(_ item: String) {
        if item == "Privacy_Accessibility" {
            toolkit?.requestAccessibility()
            return
        }
        if let address = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(item)") {
            NSWorkspace.shared.open(address)
        }
    }

    func beginScrollingScreenshot() { prepareCapture { $0.beginScrollingScreenshot() } }
    func previewScrollingScreenshot() { toolkit?.previewScrollingScreenshot(); refresh() }
    func cancelScrollingScreenshot() { toolkit?.cancelScrollingScreenshot(); refresh() }

    func captureFixedRegion(toFile: Bool = false) {
        prepareCapture { $0.startScreenshot(mode: "fixed-region", destination: toFile ? "file" : "clipboard") }
    }

    func capturePointedWindow(toFile: Bool = false) {
        toolkit?.captureWindowUnderCursor(destination: toFile ? "file" : "clipboard", afterDelay: true)
        refresh()
    }

    func cancelPointedWindow() {
        toolkit?.windowCaptureDelay?.cancel()
        toolkit?.windowCaptureDelay = nil
        refresh()
    }

    func captureRegion() { prepareCapture { $0.startScreenshot(mode: "region", destination: "clipboard") } }
    func saveRegion() { prepareCapture { $0.startScreenshot(mode: "region", destination: "file") } }
    func captureLastRegion(toFile: Bool = false) {
        prepareCapture { $0.startScreenshot(mode: "last-region", destination: toFile ? "file" : "clipboard") }
    }

    func captureAnnotation() { prepareCapture { $0.screenshotAnnotate() } }
    func imageAnnotation() { toolkit?.chooseImageForAnnotation() }
    func clipboardAnnotation() { toolkit?.clipboardAnnotate() }
    func captureOCR() { prepareCapture { $0.screenshotOCR() } }
    func imageOCR() { toolkit?.chooseImageForOCR() }
    func clipboardOCR() { toolkit?.clipboardOCR() }
    func capturePin() { prepareCapture { $0.screenshotPin() } }
    func clipboardPin() { toolkit?.clipboardPin(); refresh() }
    func togglePins() { toolkit?.togglePinnedImages(); refresh() }
    func showPinLibrary() { toolkit?.showPinLibrary(); refresh() }
    func delayedScreenshot() { prepareCapture { $0.startScreenshot(mode: "delay", destination: "file") } }

    func manageFinder() { FIFinderSyncController.showExtensionManagementInterface() }
}
