import Foundation

struct SettingsTopic: Identifiable {
    let page: SettingsView.Page
    let title: String
    let keywords: String
    var id: String { title }

    init(_ page: SettingsView.Page, _ title: String, _ keywords: String) {
        self.page = page
        self.title = title
        self.keywords = keywords
    }

    static let defaultFavorites = "剪贴板历史|鼠标滚轮|状态与充电设置|截图与录屏快捷键"

    static func favorites(in value: String) -> [Self] {
        value.split(separator: "|").compactMap { title in all.first { $0.title == title } }
    }

    static let all: [Self] = [
        .init(.general, "启动", "开机自启 登录项"),
        .init(.general, "菜单快捷键", "全局组合键 热键"),
        .init(.general, "菜单栏", "收起 隐藏 图标 分隔线 Hidden Bar"),
        .init(.general, "kintool 菜单内容", "顺序 排序 自定义 隐藏 分组"),
        .init(.input, "鼠标滚轮", "反转 方向 速度 倍速 LinearMouse"),
        .init(.input, "Windows 键盘修饰键", "外接 映射 Alt Win Command Option Control Ctrl Caps Lock"),
        .init(.input, "输入法", "锁定 InputLock"),
        .init(.input, "按应用记住输入法", "自动切换 输入源 规则 InputLock"),
        .init(.files, "剪贴板历史", "复制 粘贴 纯文本 搜索 快捷键 剪切板 iCopy"),
        .init(.files, "文件暂存架", "拖放 分区 侧键 手势 快捷键 Dockside BetterAndBetter"),
        .init(.finder, "访达扩展", "Finder 超级右键 启用"),
        .init(.finder, "扩展目录", "外接硬盘 监视 Finder"),
        .init(.finder, "常用目标文件夹", "复制 移动 目标目录"),
        .init(.finder, "文件操作", FinderCommand.generalCommands.map(\.title).joined(separator: " ") + " 超级右键"),
        .init(.finder, "压缩与解压", FinderCommand.archiveCommands.map(\.title).joined(separator: " ") + " FastZip 加密"),
        .init(.pdf, "快速查看", "访达 预览文档"),
        .init(.pdf, "全局快捷键", "预览 热键"),
        .init(.system, "应用卸载", "XApp 清理 记录"),
        .init(.system, "专注与显示", "HazeOver 聚焦 调暗 窗口 例外 强度 快捷键"),
        .init(.battery, "状态与充电设置", "Battery 健康 电量 上限 温度 温控 内存 占用 压力 提醒 循环 菜单栏 功率"),
        .init(.switches, "显示与唤醒", "One Switch 防睡眠 常亮 休眠 锁屏 锁定键盘 清洁 分辨率 能耗"),
        .init(.switches, "界面与窗口", "One Switch 深色 隐藏 Dock 程序坞 桌面 免打扰 台前调度"),
        .init(.switches, "音频和文件", "One Switch 麦克风 静音 耳机 音乐 推出 磁盘 清空 剪贴板 废纸篓 Xcode"),
        .init(.images, "区域截图", "iShot 重截 上次选区 框选"),
        .init(.images, "固定尺寸与窗口截图", "iShot 光标 宽高"),
        .init(.images, "滚动长截图", "iShot 拼接 长图"),
        .init(.images, "截图与录屏快捷键", "iShot 截屏 热键"),
        .init(.images, "屏幕录制", "iShot 录屏 MP4 系统音频 区域"),
        .init(.images, "麦克风录音", "暂停 M4A"),
        .init(.images, "截图标注与取色", "画笔 箭头 编辑 HEX"),
        .init(.images, "文字识别", "OCR 图片 提取文字 识字"),
        .init(.images, "贴图", "置顶 图库 浮窗"),
        .init(.images, "延时截图", "倒计时"),
        .init(.permissions, "隐私与扩展", "授权 辅助功能 屏幕录制 输入监控 麦克风 Finder"),
        .init(.permissions, "功能检查", "测试 粘贴 滚轮 截图"),
        .init(.permissions, "当前安装", "路径 升级 授权失效")
    ]

    static func search(_ query: String) -> [Self] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return all.compactMap { topic -> (Self, Int)? in
            let title = topic.title.lowercased()
            let aliases = topic.keywords.lowercased()
            let page = topic.page.rawValue.lowercased()
            var score = 0
            for word in words {
                if title.contains(word) { score += 4 }
                else if aliases.contains(word) { score += 2 }
                else if page.contains(word) { score += 1 }
                else { return nil }
            }
            return (topic, score)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
