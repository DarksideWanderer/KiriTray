import SwiftUI

/// The sidebar and overview share one ordered list of destinations.
enum ToolGroup: String, CaseIterable, Identifiable {
    case quick = "快捷工具"
    case windows = "窗口与菜单栏"
    case files = "文件与应用"
    case system = "系统与设置"

    var id: Self { self }

    var sections: [AppSection] {
        switch self {
        case .quick: [.finder, .screenshot, .clipboard, .shortcuts]
        case .windows: [.windows, .iTab, .menuBar]
        case .files: [.disk, .junk, .archives, .applications]
        case .system: [.sound, .system, .automation, .permissions]
        }
    }
}

enum AppSection: String, CaseIterable, Identifiable {
    case overview, system, sound, disk, junk, applications, clipboard, archives, screenshot
    case finder, shortcuts, windows, iTab, menuBar, automation, permissions

    var id: String { rawValue }

    private var presentation: (title: String, symbol: String, detail: String) {
        switch self {
        case .overview: ("概览", "square.grid.2x2", "所有工具")
        case .finder: ("右键与 Finder 工具", "folder", "设置右键菜单、文件模板和常用目录")
        case .screenshot: ("截图与录屏", "camera.viewfinder", "截取区域、拼接长图或录制屏幕")
        case .clipboard: ("iCopy 剪贴板", "clipboard", "搜索历史、收藏和快捷短语")
        case .shortcuts: ("FlyKey 快捷键", "keyboard", "双击 Command 查看当前应用的快捷键")
        case .windows: ("iDock 窗口预览", "macwindow.on.rectangle", "悬停 Dock 图标预览和管理窗口")
        case .iTab: ("iTab 窗口切换", "rectangle.on.rectangle", "用 ⌥Tab 切换窗口，设置范围和顺序")
        case .menuBar: ("iBar 菜单栏", "menubar.rectangle", "排列、隐藏和访问菜单栏图标")
        case .junk: ("垃圾筛选", "trash", "查找旧缓存、日志、临时文件和疑似残留")
        case .sound: ("音量与混音", "speaker.wave.2", "切换音频设备，调节系统与应用音量")
        case .disk: ("磁盘空间", "internaldrive", "扫描文件夹，按占用大小查看内容")
        case .archives: ("压缩解压", "archivebox", "创建或解开归档，查看任务状态")
        case .applications: ("应用管理", "app.badge", "查找应用和关联文件，选择移到废纸篓")
        case .system: ("系统监测", "gauge.with.dots.needle.50percent", "查看 CPU、内存、磁盘与网络用量")
        case .automation: ("自动化规则", "bolt.badge.clock", "查看运行中的应用，配置退出规则")
        case .permissions: ("权限管理", "hand.raised", "检查权限并打开相应的系统设置")
        }
    }

    var title: String { presentation.title }
    var symbol: String { presentation.symbol }
    var detail: String { presentation.detail }
}
