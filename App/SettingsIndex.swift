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
        .init(.general, "启动", "开机自启 开机启动 开机自动启动 登录项 开机自启动"),
        .init(.general, "菜单快捷键", "全局组合键 热键"),
        .init(.general, "菜单栏", "收起 隐藏 图标 分隔线 Hidden Bar"),
        .init(.general, "kintool 菜单内容", "顺序 排序 自定义 隐藏 分组"),
        .init(.input, "鼠标滚轮", "反转 反向 滚轮方向 滚动速度 滚轮速度 倍速 LinearMouse"),
        .init(.input, "Windows 键盘修饰键", "外接 键位映射 键盘映射 键位互换 Alt Win Command Option Control Ctrl Caps Lock Windows键盘"),
        .init(.input, "输入法", "锁定 InputLock"),
        .init(.input, "按应用记住输入法", "自动切换 输入源 规则 InputLock"),
        .init(.files, "剪贴板历史", "复制 粘贴 纯文本 搜索 快捷键 剪切板 粘贴板 复制历史 剪贴板管理 iCopy"),
        .init(.files, "剪贴板隐私与清理", "记录图片 排除应用 忽略应用 隐私 例外 置顶 分组 删除 清空 清理记录 过滤 iCopy"),
        .init(.files, "文件暂存架", "拖放 分区 侧键 手势 快捷键 Dockside BetterAndBetter"),
        .init(.finder, "访达扩展", "Finder 超级右键 启用 仅显示大小 文件大小 文件夹大小 右键大小 右键显示大小 空白处 外接磁盘 卷"),
        .init(.finder, "扩展目录", "外接硬盘 监视 Finder 云盘 iCloud 右键目录"),
        .init(.finder, "常用目标文件夹", "复制 移动 目标目录"),
        .init(.finder, "文件操作", FinderCommand.generalCommands.map(\.title).joined(separator: " ") + " 超级右键"),
        .init(.finder, "压缩与解压", FinderCommand.archiveCommands.map(\.title).joined(separator: " ") + " FastZip 加密 解压缩 文件压缩 解压密码"),
        .init(.pdf, "快速查看", "访达 预览文档 PDF预览"),
        .init(.pdf, "全局快捷键", "预览 热键"),
        .init(.system, "应用卸载", "XApp 清理 记录"),
        .init(.system, "专注与显示", "HazeOver 聚焦 调暗 窗口 例外 强度 快捷键 暗化 专注模式"),
        .init(.battery, "资源趋势", "曲线 历史 温度 内存 监测 功率 电量 图表 内存曲线 CPU温度 芯片温度"),
        .init(.battery, "状态与充电设置", "Battery 电池健康 电池电量 充电上限 电池温度 采样间隔 系统温控 内存占用 内存压力 提醒 循环 菜单栏 功率"),
        .init(.switches, "显示与唤醒", "One Switch 防睡眠 常亮 休眠 锁屏 锁定键盘 清洁 分辨率 能耗"),
        .init(.switches, "界面与窗口", "One Switch 深色 隐藏 Dock 程序坞 桌面 免打扰 台前调度"),
        .init(.switches, "音频和文件", "One Switch 麦克风 静音 耳机 音乐 推出 磁盘 清空 剪贴板 废纸篓 Xcode"),
        .init(.images, "保存位置", "截屏 截图 录屏 录音 快捷键 默认操作 输出文件夹 路径 PNG MP4 M4A 截图保存位置 录屏保存位置 录音保存位置 截图路径"),
        .init(.images, "区域截图", "iShot 重截 上次选区 框选 隐藏设置 收起设置窗口"),
        .init(.images, "固定尺寸与窗口截图", "iShot 光标 宽高"),
        .init(.images, "滚动长截图", "iShot 拼接 长图"),
        .init(.images, "截图与录屏快捷键", "iShot 截屏 热键 截图快捷键 截屏快捷键 录屏快捷键 录像快捷键"),
        .init(.images, "屏幕录制", "iShot 录屏 MP4 系统音频 区域 录屏帧率 录屏声音 fps 鼠标 指针"),
        .init(.images, "麦克风录音", "暂停 M4A"),
        .init(.images, "截图标注与取色", "画笔 箭头 编辑 HEX"),
        .init(.images, "文字识别", "OCR 图片 提取文字 识字"),
        .init(.images, "贴图", "置顶 图库 浮窗"),
        .init(.images, "延时截图", "倒计时"),
        .init(.permissions, "隐私与扩展", "授权 辅助功能 屏幕录制 输入监控 麦克风 Finder 辅助功能权限 录屏权限 截图权限 访达扩展权限"),
        .init(.permissions, "功能检查", "测试 粘贴 滚轮 截图"),
        .init(.permissions, "当前安装", "路径 升级 授权失效")
    ]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let index = all.map { topic in
        (topic: topic, title: normalized(topic.title), aliases: normalized(topic.keywords),
         page: normalized(topic.page.rawValue))
    }

    static func search(_ query: String) -> [Self] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        return index.compactMap { item -> (Self, Int)? in
            var score = 0
            for word in words {
                if item.title == word { score += 12 }
                else if item.title.contains(word) { score += 6 }
                else if item.aliases.contains(word) { score += 3 }
                else if item.page.contains(word) { score += 1 }
                else { return nil }
            }
            return (item.topic, score)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
