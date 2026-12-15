import AppKit

/// Shared by the Finder extension and the cloud-directory modifier-click menu.
enum FinderContextMenu {
    static func make(context: FinderMenuRequest, configuration: FinderMenuConfiguration, target: AnyObject, selector: Selector, registry: FinderMenuActionRegistry? = nil) -> NSMenu {
        let strings = L10n.forLanguage(configuration.language)
        let menu = NSMenu(title: strings.text("taio.context.menu"))
        guard context.selected.count <= FinderMenuRequest.maximumSelection else {
            let warning = NSMenuItem(title: strings.text("select.up.to.at.a.time", "\(FinderMenuRequest.maximumSelection)"), action: nil, keyEquivalent: "")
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
        let templates = NSMenuItem(title: strings.text("new.file"), action: nil, keyEquivalent: "")
        templates.image = MenuIcon.newFile.image
        let templateMenu = NSMenu()
        for (id, name) in [("txt", strings.text("plain.text")), ("md", "Markdown"), ("json", "JSON"), ("csv", strings.text("csv.table")), ("html", "HTML"), ("rtf", strings.text("rtf.document")), ("swift", strings.text("swift.source")), ("py", strings.text("python.source")), ("sh", strings.text("shell.script"))] {
            add(name, "newFile", .document, id, to: templateMenu)
        }
        templates.submenu = templateMenu; menu.addItem(templates)
        let common = NSMenuItem(title: strings.text("favorite.folders"), action: nil, keyEquivalent: "")
        common.image = MenuIcon.locations.image
        let commonMenu = NSMenu()
        for directory in configuration.directories { add(directory.name, "openCommon", .locations, directory.id, to: commonMenu) }
        if configuration.directories.isEmpty { let empty = NSMenuItem(title: strings.text("no.favorite.folders"), action: nil, keyEquivalent: ""); empty.isEnabled = false; commonMenu.addItem(empty) }
        add(strings.text("manage.favorite.folders"), "settings", .settings, to: commonMenu)
        common.submenu = commonMenu; menu.addItem(common)
        if !context.selected.isEmpty {
            let compress = NSMenuItem(title: strings.text("taio.compress"), action: nil, keyEquivalent: "")
            compress.image = MenuIcon.archive.image
            let formats = NSMenu()
            add(strings.text("compress.as.zip.archiveview"), "compress", .archive, "zip", to: formats)
            add(strings.text("compress.as.tar.gz"), "compress", .archive, "tar.gz", to: formats)
            compress.submenu = formats; menu.addItem(compress)
        }
        add(strings.text("taio.screenshot"), "screenshot", .camera)
        add(strings.text("copy.path"), "copyPath", .copy)
        add(strings.text("add.to.favorite.folders"), "addCommon", .favorite)
        add(strings.text("toggle.hidden.files"), "toggleHidden", .reveal)
        add(strings.text("open.in.terminal"), "terminal", .terminal)
        add(strings.text("scan.disk.space"), "scan", .storage)
        if !context.selected.isEmpty && !configuration.directories.isEmpty {
            let send = NSMenuItem(title: strings.text("send.files.to"), action: nil, keyEquivalent: "")
            send.image = MenuIcon.send.image
            let submenu = NSMenu()
            for directory in configuration.directories {
                add(strings.text("copy.to", "\(directory.name)"), "sendCopy", .copy, directory.id, to: submenu)
                add(strings.text("move.to", "\(directory.name)"), "sendMove", .locations, directory.id, to: submenu)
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
