import Testing
@testable import TAIO

struct MenuBarItemLabelTests {
    private func item(_ owner: String, _ title: String, slot: String = "") -> ManagedMenuBarItem {
        ManagedMenuBarItem(id: "\(owner)|\(title)\(slot)", title: title, applicationName: owner,
                           help: nil, originalPosition: nil, size: nil, positionSettable: true,
                           ownerPID: 42, windowID: nil, element: nil)
    }

    @Test func genericTitlesUseDistinctApplicationNamesWithoutChangingIdentity() {
        let remote = item("RustDesk", "Item-0")
        let shot = item("iShotProHelper", "Item-0")
        let uu = item("UU远程", "Item-12")
        let labels = MenuBarItemLabel.labels(for: [remote, shot, uu])
        #expect(labels["RustDesk|Item-0"]?.text == "RustDesk")
        #expect(labels[shot.id]?.text == "iShotProHelper")
        #expect(labels[uu.id]?.text == "UU远程")
        #expect(remote.title == "Item-0")
        #expect(remote.id == "RustDesk|Item-0")
    }

    @Test func onlyWholePlaceholderNamesAndTheKnownTimeMachineHostAreReplaced() {
        let backup = item("SystemUIServer", "TimeMachineMenuExtra.TMMenuExtraHost")
        #expect(backup.displayLabel.text == "Time Machine")
        #expect(item("Example", "Example").displayLabel.text == "Example")
        #expect(item("Example", " item-5 ").displayLabel.text == "Example")
        for name in ["Item-", "Item-0 Status", "My Item-1", "Item-12a"] {
            let label = item("Example", name).displayLabel
            #expect(label.title == name)
            #expect(label.subtitle == "Example")
        }
    }

    @Test func numbersFollowIdentityAcrossReorderingIncludingDuplicateWindows() {
        let a = item("App", "Item-2", slot: "|slot:1")
        let b = item("App", "Item-2", slot: "|slot:2")
        let c = item("App", "Item-10")
        let labels = MenuBarItemLabel.labels(for: [c, b, a])
        #expect(labels[a.id]?.text == "App 1")
        #expect(labels[b.id]?.text == "App 2")
        #expect(labels[c.id]?.text == "App 3")
        #expect(labels == MenuBarItemLabel.labels(for: [b, a, c]))
    }

    @Test func fixedIconsRetainTheLocalizedLockExplanation() {
        let clock = item("Control Center", "Clock")
        #expect(clock.displayLabel.subtitle == L10n.tr("system.fixed", "Control Center"))
    }
}
