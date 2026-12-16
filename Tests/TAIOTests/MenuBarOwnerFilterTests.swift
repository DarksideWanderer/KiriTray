import Foundation
import Testing
@testable import TAIO

struct MenuBarOwnerFilterTests {
    @Test func removalAndRestorationIncludeNestedLoginItems() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        let helper = app.appendingPathComponent("Contents/Library/LoginItems/Helper.app", isDirectory: true)
        try files.createDirectory(at: helper, withIntermediateDirectories: true)
        #expect(MenuBarOwnerFilter.status(bundle: app, executable: nil) == .present)
        #expect(MenuBarOwnerFilter.status(bundle: helper, executable: nil) == .present)

        // Use only a private fixture, never the user's actual Trash.
        for bin in [".Trash", ".Trashes/501"] {
            let trash = root.appendingPathComponent(bin, isDirectory: true)
            try files.createDirectory(at: trash, withIntermediateDirectories: true)
            let moved = trash.appendingPathComponent("Example.app", isDirectory: true)
            try files.moveItem(at: app, to: moved)
            #expect(MenuBarOwnerFilter.status(bundle: app, executable: nil) == .removed)
            #expect(MenuBarOwnerFilter.status(bundle: helper, executable: nil) == .removed)
            #expect(MenuBarOwnerFilter.status(bundle: moved, executable: nil) == .removed)
            #expect(MenuBarOwnerFilter.status(bundle: nil, executable: helper.appendingPathComponent("Contents/MacOS/Helper")) == .removed)
            try files.moveItem(at: moved, to: app)
            #expect(MenuBarOwnerFilter.status(bundle: helper, executable: nil) == .present)
        }
    }

    @Test func unbundledOwnersNeedNoInstallationRecord() {
        #expect(MenuBarOwnerFilter.status(bundle: nil, executable: nil) == .present)
        #expect(MenuBarOwnerFilter.status(bundle: nil, executable: URL(fileURLWithPath: "/usr/libexec/example")) == .present)
        var filter = MenuBarOwnerFilter()
        filter.beginRefresh()
        #expect(filter.includes(1, hasLiveWindow: true) { _ in .unregistered })
        #expect(!filter.includes(1, hasLiveWindow: false) { _ in .unregistered })
        #expect(!filter.includes(2, hasLiveWindow: true) { _ in .removed })
        #expect(!filter.includes(2, hasLiveWindow: false) { _ in .removed })
    }

    @Test func runningProcessIsRecheckedWithoutLosingItsSavedPositionOrMode() {
        let start = ContinuousClock.now
        let saved = ["A", "B", "C"]
        let modes: [String: MenuBarVisibilityMode] = ["A": .alwaysHidden, "B": .alwaysHidden, "C": .hidden]
        var status = MenuBarOwnerFilter.Status.present
        var checks = 0
        var filter = MenuBarOwnerFilter()
        func visible(_ time: Duration) -> [String] {
            filter.beginRefresh(now: start + time)
            let live = saved.filter { id in
                id != "B" || filter.includes(10, hasLiveWindow: true) { _ in checks += 1; return status }
            }
            let merged = MenuBarLayoutPolicy.merge(saved: saved, discovered: live)
            #expect(merged == saved)
            return MenuBarLayoutPolicy.ordered(merged.filter { live.contains($0) }, modes: modes)
        }
        #expect(visible(.zero) == saved)
        #expect(visible(.milliseconds(100)) == saved)
        #expect(checks == 1)
        status = .removed
        #expect(visible(.seconds(2)) == ["A", "C"])
        status = .present
        #expect(visible(.seconds(4)) == saved)
        #expect(checks == 3)
    }
}
