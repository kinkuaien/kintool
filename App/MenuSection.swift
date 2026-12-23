enum MenuSection: String, CaseIterable, Identifiable {
    case screenshots, video, audio, mouse, menuBar, system, shelf, clipboard

    var id: Self { self }

    var title: String {
        switch self {
        case .screenshots: "截图与贴图"
        case .video: "屏幕录制"
        case .audio: "麦克风录音"
        case .mouse: "鼠标滚轮"
        case .menuBar: "菜单栏整理"
        case .system: "系统工具"
        case .shelf: "文件暂存架与侧键"
        case .clipboard: "剪贴板历史"
        }
    }

    static func order(restoring stored: [String]) -> [Self] {
        var seen = Set<Self>()
        return (stored.compactMap(Self.init(rawValue:)) + allCases).filter { seen.insert($0).inserted }
    }
}
