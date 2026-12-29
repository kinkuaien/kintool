import AppKit
import Carbon

struct MenuShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    static let standard = Self(keyCode: UInt32(kVK_ANSI_1),
                               modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: "1")

    var isValid: Bool {
        let allowed = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        let required = UInt32(controlKey | optionKey | cmdKey)
        return keyCode <= 127 && modifiers & required != 0 && modifiers & ~allowed == 0
            && !keyName.isEmpty && keyName.count <= 12
    }

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].compactMap {
            modifiers & UInt32($0.0) == 0 ? nil : $0.1
        }.joined() + keyName
    }

    static func from(_ event: NSEvent) -> Self? {
        guard event.type == .keyDown, !event.isARepeat else { return nil }
        var flags: UInt32 = 0
        for (appKit, carbon) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey),
                                 (.shift, shiftKey), (.command, cmdKey)] where event.modifierFlags.contains(appKit) {
            flags |= UInt32(carbon)
        }
        let code = Int(event.keyCode)
        let specialNames = [
            kVK_Space: "空格", kVK_Tab: "Tab", kVK_Return: "Return", kVK_ANSI_KeypadEnter: "Enter",
            kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "Esc", kVK_Home: "Home", kVK_End: "End",
            kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        let basic = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        let name = specialNames[code] ?? functionKeys.firstIndex(of: code).map { "F\($0 + 1)" } ?? basic.uppercased()
        let binding = Self(keyCode: UInt32(event.keyCode), modifiers: flags, keyName: name)
        return binding.isValid ? binding : nil
    }

    func sharesKeys(with other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }
}

enum CaptureShortcut: String, CaseIterable, Identifiable {
    case screenshot, lastRegionScreenshot, fixedRegionScreenshot, pointedWindowScreenshot
    case startVideo, startRegionVideo, stopVideo

    var id: Self { self }
    var requiresVideo: Bool {
        switch self {
        case .startVideo, .startRegionVideo, .stopVideo: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .screenshot: "区域截图"
        case .lastRegionScreenshot: "重截上次选区"
        case .fixedRegionScreenshot: "固定尺寸截图"
        case .pointedWindowScreenshot: "光标下窗口截图"
        case .startVideo: "开始录屏"
        case .startRegionVideo: "开始区域录屏"
        case .stopVideo: "停止录屏"
        }
    }

    var detail: String {
        switch self {
        case .screenshot: "框选屏幕区域，\(ScreenshotAction.shortcut.title)。"
        case .lastRegionScreenshot: "重复截取上次选区，\(ScreenshotAction.shortcut.title)。"
        case .fixedRegionScreenshot: "定位固定选区，点击后\(ScreenshotAction.shortcut.title)。"
        case .pointedWindowScreenshot: "截取光标下的窗口，\(ScreenshotAction.shortcut.title)。"
        case .startVideo: "选择屏幕或窗口，录制画面。"
        case .startRegionVideo: "框选一块显示器内的区域并录制画面。"
        case .stopVideo: "停止录制并保存 MP4，也可取消录屏选区。"
        }
    }

    @MainActor
    func makeCenter(defaults: UserDefaults = .standard) -> ShortcutCenter {
        let key: (code: Int, name: String, signature: OSType)
        switch self {
        case .screenshot: key = (kVK_ANSI_4, "4", 0x4B434150)
        case .lastRegionScreenshot: key = (kVK_ANSI_9, "9", 0x4B434C52)
        case .fixedRegionScreenshot: key = (kVK_ANSI_F, "F", 0x4B434653)
        case .pointedWindowScreenshot: key = (kVK_ANSI_W, "W", 0x4B435057)
        case .startVideo: key = (kVK_ANSI_5, "5", 0x4B565354)
        case .startRegionVideo: key = (kVK_ANSI_0, "0", 0x4B565247)
        case .stopVideo: key = (kVK_ANSI_6, "6", 0x4B565350)
        }
        return ShortcutCenter(defaults: defaults, keyPrefix: rawValue + "Shortcut",
                              defaultBinding: MenuShortcut(keyCode: UInt32(key.code),
                                  modifiers: UInt32(controlKey | optionKey | shiftKey), keyName: key.name),
                              signature: key.signature)
    }
}

@MainActor
final class ShortcutCenter {
    private var handle: EventHotKeyRef?
    private var listener: EventHandlerRef?
    private var handler: (() -> Void)?
    private var activeID: UInt32 = 0
    private var nextID: UInt32 = 1
    private let defaults: UserDefaults
    private let enabledKey: String
    private let bindingKey: String
    nonisolated private let signature: OSType

    private(set) var binding = MenuShortcut.standard
    private(set) var errorMessage = ""
    var enabled: Bool { handle != nil }

    init(defaults: UserDefaults = .standard, keyPrefix: String = "menuShortcut",
         defaultBinding: MenuShortcut = .standard, signature: OSType = 0x4D546B74) {
        self.defaults = defaults
        enabledKey = keyPrefix + "Enabled"
        bindingKey = keyPrefix + "Binding"
        self.signature = signature
        binding = defaultBinding
        if let data = defaults.data(forKey: bindingKey),
           let saved = try? PropertyListDecoder().decode(MenuShortcut.self, from: data), saved.isValid {
            binding = saved
        }
    }

    func restore(active: Bool = true, openMenu: @escaping () -> Void) {
        handler = openMenu
        if active { resume() }
    }

    func resume() {
        if defaults.bool(forKey: enabledKey) { setEnabled(true) }
    }

    func setEnabled(_ enable: Bool) {
        errorMessage = ""
        if !enable {
            stop()
            defaults.set(false, forKey: enabledKey)
        } else if !enabled {
            guard register(binding, keep: true) else { return }
            defaults.set(true, forKey: enabledKey)
        }
    }

    @discardableResult
    func updateBinding(_ candidate: MenuShortcut) -> Bool {
        guard candidate.isValid else { return false }
        errorMessage = ""
        guard let encoded = try? PropertyListEncoder().encode(candidate) else { return false }
        if !enabled || !candidate.sharesKeys(with: binding) {
            guard register(candidate, keep: enabled) else { return false }
        }
        binding = candidate
        defaults.set(encoded, forKey: bindingKey)
        return true
    }

    private func register(_ candidate: MenuShortcut, keep: Bool) -> Bool {
        if keep, !installListener() { return false }
        let newID = nextID
        nextID = nextID == UInt32.max ? 1 : nextID + 1
        var replacement: EventHotKeyRef?
        let result = RegisterEventHotKey(candidate.keyCode, candidate.modifiers,
                                         EventHotKeyID(signature: signature, id: newID), GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &replacement)
        guard result == noErr, let replacement else {
            errorMessage = "快捷键不可用，可能已被占用（\(result)）。"
            if !enabled { stop() }
            return false
        }
        if keep {
            if let handle { UnregisterEventHotKey(handle) }
            handle = replacement
            activeID = newID
        } else {
            UnregisterEventHotKey(replacement)
        }
        return true
    }

    private func installListener() -> Bool {
        if listener != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<ShortcutCenter>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == center.signature else { return OSStatus(eventNotHandledErr) }
            let keyID = id.id
            DispatchQueue.main.async { [weak center] in
                guard let center, center.activeID == keyID else { return }
                center.handler?()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &listener)
        if status != noErr { errorMessage = "快捷键监听失败（\(status)）。" }
        return status == noErr
    }

    func stop() {
        if let handle { UnregisterEventHotKey(handle) }
        if let listener { RemoveEventHandler(listener) }
        handle = nil
        listener = nil
        activeID = 0
    }
}
