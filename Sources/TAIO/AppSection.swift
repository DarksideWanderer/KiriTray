import SwiftUI

/// The sidebar and overview share one ordered list of destinations.
enum ToolGroup: String, CaseIterable, Identifiable {
    case quick, windows, files, system

    var title: String {
        switch self {
        case .quick: L10n.tr("quick.tools")
        case .windows: L10n.tr("windows.menu.bar")
        case .files: L10n.tr("files.apps")
        case .system: L10n.tr("system.settings")
        }
    }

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
        case .overview: (L10n.tr("overview"), "square.grid.2x2", L10n.tr("all.tools"))
        case .finder: (L10n.tr("finder.tools"), "folder", L10n.tr("set.up.context.menus.templates.and.favorite.folders"))
        case .screenshot: (L10n.tr("screen.capture"), "camera.viewfinder", L10n.tr("capture.a.region.stitch.a.scrolling.screenshot.or"))
        case .clipboard: (L10n.tr("icopy.clipboard"), "clipboard", L10n.tr("search.history.favorites.and.snippets"))
        case .shortcuts: (L10n.tr("flykey.shortcuts"), "keyboard", L10n.tr("double.tap.command.to.see.shortcuts.for.the"))
        case .windows: (L10n.tr("idock.previews"), "macwindow.on.rectangle", L10n.tr("hover.over.dock.icons.to.preview.and.manage"))
        case .iTab: (L10n.tr("itab.switcher"), "rectangle.on.rectangle", L10n.tr("switch.windows.with.tab.and.set.scope.and"))
        case .menuBar: (L10n.tr("ibar.menu.bar"), "menubar.rectangle", L10n.tr("arrange.hide.and.access.menu.bar.icons"))
        case .junk: (L10n.tr("junk.files"), "trash", L10n.tr("find.old.caches.logs.temporary.and.leftover.files"))
        case .sound: (L10n.tr("volume.mixer"), "speaker.wave.2", L10n.tr("switch.devices.and.adjust.system.and.app.volume"))
        case .disk: (L10n.tr("disk.space"), "internaldrive", L10n.tr("scan.folders.and.browse.by.size"))
        case .archives: (L10n.tr("archives"), "archivebox", L10n.tr("create.or.extract.archives.and.track.progress"))
        case .applications: (L10n.tr("app.manager"), "app.badge", L10n.tr("find.apps.and.related.files.to.move.to"))
        case .system: (L10n.tr("system.monitor"), "gauge.with.dots.needle.50percent", L10n.tr("view.cpu.memory.disk.and.network.usage"))
        case .automation: (L10n.tr("automation"), "bolt.badge.clock", L10n.tr("manage.running.apps.and.set.quit.rules"))
        case .permissions: (L10n.tr("permissions"), "hand.raised", L10n.tr("check.access.and.open.system.settings"))
        }
    }

    var title: String { presentation.title }
    var symbol: String { presentation.symbol }
    var detail: String { presentation.detail }
}
