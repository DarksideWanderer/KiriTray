import AppKit

/// Shared by the Finder extension and the cloud-directory modifier-click menu.
enum FinderContextMenu {
    static func make(context: FinderMenuRequest, configuration: FinderMenuConfiguration, target: AnyObject, selector: Selector, registry: FinderMenuActionRegistry? = nil) -> NSMenu {
        let menu = NSMenu(title: "TAIO 超级右键")
        guard context.selected.count <= FinderMenuRequest.maximumSelection else {
            let warning = NSMenuItem(title: "TAIO 一次最多处理 \(FinderMenuRequest.maximumSelection) 项，请分批选择", action: nil, keyEquivalent: "")
            warning.isEnabled = false
            menu.addItem(warning)
            return menu
        }
        var actions: [(NSMenuItem, FinderMenuRequest)] = []
        func add(_ title: String, _ action: String, _ icon: MenuIcon, _ parameter: String? = nil, to parent: NSMenu? = nil) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            var request = context; request.action = action; request.parameter = parameter
            // Finder copies only the scalar tag reliably. The local menu stays
            // in process and can keep the value with its shared selection array.
            if registry != nil { actions.append((item, request)) }
            else { item.representedObject = request }
            item.target = target
            item.image = icon.image
            (parent ?? menu).addItem(item)
        }
        let templates = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
        templates.image = MenuIcon.newFile.image
        let templateMenu = NSMenu()
        for (id, name) in [("txt", "纯文本"), ("md", "Markdown"), ("json", "JSON"), ("csv", "CSV 表格"), ("html", "HTML"), ("rtf", "RTF 文稿"), ("swift", "Swift 源文件"), ("py", "Python 源文件"), ("sh", "Shell 脚本")] {
            add(name, "newFile", .document, id, to: templateMenu)
        }
        templates.submenu = templateMenu; menu.addItem(templates)
        let common = NSMenuItem(title: "常用目录", action: nil, keyEquivalent: "")
        common.image = MenuIcon.locations.image
        let commonMenu = NSMenu()
        for directory in configuration.directories { add(directory.name, "openCommon", .locations, directory.id, to: commonMenu) }
        if configuration.directories.isEmpty { let empty = NSMenuItem(title: "尚未添加常用目录", action: nil, keyEquivalent: ""); empty.isEnabled = false; commonMenu.addItem(empty) }
        add("管理常用目录…", "settings", .settings, to: commonMenu)
        common.submenu = commonMenu; menu.addItem(common)
        if !context.selected.isEmpty {
            let compress = NSMenuItem(title: "TAIO 压缩", action: nil, keyEquivalent: "")
            compress.image = MenuIcon.archive.image
            let formats = NSMenu()
            add("压缩为 ZIP…", "compress", .archive, "zip", to: formats)
            add("压缩为 TAR.GZ…", "compress", .archive, "tar.gz", to: formats)
            compress.submenu = formats; menu.addItem(compress)
        }
        add("TAIO 截图", "screenshot", .camera)
        add("复制路径", "copyPath", .copy)
        add("添加到常用目录", "addCommon", .favorite)
        add("切换隐藏文件显示", "toggleHidden", .reveal)
        add("在终端打开", "terminal", .terminal)
        add("扫描磁盘空间", "scan", .storage)
        if !context.selected.isEmpty && !configuration.directories.isEmpty {
            let send = NSMenuItem(title: "发送文件到…", action: nil, keyEquivalent: "")
            send.image = MenuIcon.send.image
            let submenu = NSMenu()
            for directory in configuration.directories {
                add("复制到 \(directory.name)", "sendCopy", .copy, directory.id, to: submenu)
                add("移动到 \(directory.name)", "sendMove", .locations, directory.id, to: submenu)
            }
            send.submenu = submenu; menu.addItem(send)
        }
        if let registry {
            let tags = registry.register(actions.map { $0.1 })
            for (action, tag) in zip(actions, tags) { action.0.tag = tag }
        }
        return menu
    }
}
