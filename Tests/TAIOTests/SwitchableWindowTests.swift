import AppKit
import Testing
@testable import TAIO

struct SwitchableWindowTests {
    private func entry(_ number: CGWindowID?, _ title: String, dialog: Bool = false) -> SwitchableWindows.Entry {
        (ITabWindow(id: UUID().uuidString, pid: 91, app: "Code", title: title, number: number, element: nil), dialog)
    }

    @Test func titleBarControlsCanBeAnAXDialogOrAStandardWindow() {
        let document = entry(11, "Preview — Code")
        for dialog in [true, false] {
            let controls = entry(12, "Window", dialog: dialog)
            for rows in [[controls, document], [document, controls]] {
                var requests: [CGWindowID] = []
                let windows = SwitchableWindows.forApplication(rows) { pid, id in
                    #expect(pid == 91)
                    requests.append(id)
                    return id == 12 ? CGRect(x: 19, y: 76, width: 52, height: 20)
                                    : CGRect(x: 0, y: 61, width: 2560, height: 1603)
                }
                #expect(windows.map(\.id) == [document.window.id])
                #expect(requests == [12, 11])
            }
        }
    }

    @Test func smallDialogsAwayFromTheTitleBarAndNamedWindowsSurvive() {
        let document = entry(11, "Editor")
        let dialog = entry(12, "Window", dialog: true)
        let tool = entry(13, "Tools")
        for origin in [CGPoint(x: 500, y: 400), CGPoint(x: -900, y: 12), CGPoint(x: 19, y: 600)] {
            let windows = SwitchableWindows.forApplication([document, dialog, tool]) { _, id in
                if id == 11 { return CGRect(x: 0, y: 0, width: 1200, height: 900) }
                return CGRect(origin: origin, size: CGSize(width: 52, height: 20))
            }
            #expect(windows.map(\.number) == [11, 12, 13])
        }
    }

    @Test func controlsFollowTheirOwnEditorAcrossDisplaysWithoutMergingDocuments() {
        let entries = [entry(1, "Editor"), entry(2, "Editor"), entry(3, "Window", dialog: true),
                       entry(4, "Window", dialog: true), entry(5, "Window", dialog: true)]
        let frames: [CGWindowID: CGRect] = [
            1: CGRect(x: 50, y: 60, width: 1200, height: 800),
            2: CGRect(x: -1200, y: -80, width: 1100, height: 820),
            3: CGRect(x: -1181, y: -65, width: 52, height: 20),
            4: CGRect(x: 69, y: 75, width: 52, height: 20),
            5: CGRect(x: 69, y: 75, width: 460, height: 220)
        ]
        var reads: [CGWindowID: Int] = [:]
        let windows = SwitchableWindows.forApplication(entries) { _, id in
            reads[id, default: 0] += 1
            return frames[id]
        }
        #expect(windows.map(\.number) == [1, 2, 5])
        #expect(reads.values.allSatisfy { $0 == 1 })
    }

    @Test func repeatedWindowNumberKeepsTheTitledEntryAndItsPosition() {
        let named = entry(11, "Preview")
        let second = entry(22, "Preview")
        let result = SwitchableWindows.forApplication([entry(11, "Window"), second, named, entry(22, "Window")]) { _,_ in
            Issue.record("Already resolved aliases should not query WindowServer")
            return nil
        }
        #expect(result.map(\.id) == [named.window.id, second.window.id])
    }

    @Test func sameTitlesAreNotIdentitiesAndDialogsRemainReachable() {
        let rows = [entry(1, "Window"), entry(2, "Window"), entry(3, "Window", dialog: true),
                    entry(4, "Tools"), entry(nil, "Window"), entry(nil, "Window")]
        var requests: [CGWindowID] = []
        let windows = SwitchableWindows.forApplication(rows) { _, number in
            requests.append(number)
            return CGRect(x: 0, y: 0, width: 780, height: 620)
        }
        #expect(windows.map(\.id) == rows.map { $0.window.id })
        #expect(requests == [1, 2, 3])
    }

    @Test func uncertainBoundsAndStandaloneWindowsArePreserved() {
        let rows = [entry(1, "Window"), entry(2, "Window")]
        let single = SwitchableWindows.forApplication([rows[0]]) { _,_ in
            Issue.record("A single window needs no other query")
            return nil
        }
        #expect(single.count == 1)
        let unreadable = SwitchableWindows.forApplication(rows) { _, id in id == 1 ? nil : .zero }
        #expect(unreadable.count == 2)
        let small = SwitchableWindows.forApplication(rows) { _,_ in CGRect(x: 19, y: 76, width: 52, height: 20) }
        #expect(small.count == 2)
    }
}
