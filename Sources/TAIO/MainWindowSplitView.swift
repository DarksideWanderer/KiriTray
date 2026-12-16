import AppKit
import SwiftUI

struct MainWindowSplitView<Detail: View>: View {
    @Binding var selection: AppSection?
    @ViewBuilder let detail: Detail

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                sidebarItem(.overview)
                ForEach(ToolGroup.allCases) { group in
                    Section(group.title) {
                        ForEach(group.sections) { section in sidebarItem(section) }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle(AppIdentity.name)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .background(MainSidebarLayout().frame(width: 0, height: 0))
        }
    }

    private func sidebarItem(_ section: AppSection) -> some View {
        Label(section.title, systemImage: section.symbol)
            .accessibilityIdentifier("sidebar." + section.rawValue).tag(section)
    }
}

/// Keep the detail's trailing edge fixed throughout the native sidebar animation.
/// The default behavior slides a full-width detail offscreen and resizes it at the end.
private struct MainSidebarLayout: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView,
                   let controller = split.delegate as? NSSplitViewController,
                   let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) {
                    sidebar.collapseBehavior = .useConstraints
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
