import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MenuBarControlTarget: NSObject {
    weak var store: MenuBarManagerStore?
    init(store: MenuBarManagerStore) { self.store = store }
    @objc func click(_ sender: NSStatusBarButton) {
        guard let store else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let main = NSMenuItem(title: L10n.tr("open.taio"), action: #selector(openMain), keyEquivalent: "")
            main.image = MenuIcon.main.image
            main.target = self; menu.addItem(main)
            menu.addItem(.separator())
            let toggle = NSMenuItem(title: store.monitorEnabled ? L10n.tr("pause.auto.arrange") : L10n.tr("resume.auto.arrange"), action: #selector(toggleMonitor), keyEquivalent: "")
            toggle.image = store.monitorEnabled ? MenuIcon.pause.image : MenuIcon.resume.image
            toggle.target = self; menu.addItem(toggle)
            let expand = NSMenuItem(title: L10n.tr("show.hidden.icons"), action: #selector(expand), keyEquivalent: "")
            expand.image = MenuIcon.bar.image
            expand.target = self; menu.addItem(expand)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
        } else { store.showAggregationPanel() }
    }
    @objc private func toggleMonitor() { store?.monitorEnabled.toggle() }
    @objc private func expand() { store?.showAggregationPanel() }
    @objc private func openMain() { TAIOWindowLifecycle.shared.showMainWindow() }
}

struct MenuBarManagerView: View {
    @EnvironmentObject private var store: MenuBarManagerStore
    @State private var tab = 0
    @State private var draggingID: String?
    @State private var dropTarget: MenuBarDropTarget?
    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("menu.bar.management"), selection: $tab) {
                Text(L10n.tr("icon.layout")).tag(0)
                Text(L10n.tr("general.settings")).tag(1)
            }.toolPagePicker()
            Divider()
            PermissionInlineBanner(permission: .accessibility, title: L10n.tr("menu.bar.management.needs.accessibility"), detail: L10n.tr("used.to.maintain.order.and.open.hidden.items"))
            PermissionInlineBanner(permission: .screenRecording, title: L10n.tr("icon.previews.need.screen.recording"), detail: L10n.tr("used.to.capture.and.cache.menu.bar.icons"))
            if tab == 0 {
                layout
                    .onAppear { store.startInspectorRefresh() }
                    .onDisappear { store.stopInspectorRefresh() }
            } else { settings }
            Divider()
            HStack {
                Label(store.monitorEnabled ? store.supervisionStatus : L10n.tr("auto.arrange.paused"), systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                Text(L10n.tr("items.menubarmanagerview", "\(store.items.count)"))
            }.font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .onDisappear { store.endLayoutDrag() }
        .navigationTitle(AppSection.menuBar.title)
        .toolbar {
            Button(L10n.tr("show.hidden.icons")) { store.showAggregationPanel() }
            Button { store.refresh() } label: { Label(L10n.tr("refresh"), systemImage: "arrow.clockwise") }
        }
        .onChange(of: store.layoutDragActive) { _, active in
            if !active { draggingID = nil; dropTarget = nil }
        }
        .alert(L10n.tr("menu.bar.management"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            if store.loginIssue {
                Button(L10n.tr("login.background.items")) { PermissionCenter.showSettings(for: .loginItems) }
            }
            Button(L10n.tr("ok"), role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var layout: some View {
        let rows = store.orderedItems
        let labels = MenuBarItemLabel.labels(for: rows)
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "line.3.horizontal").hidden().frame(width: 16)
                Text(L10n.tr("visibility")).frame(width: 116)
                Text(L10n.tr("icons.apps")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.tr("shortcuts")).frame(width: 160)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 10)
            List(rows) { item in
                let label = labels[item.id] ?? item.displayLabel
                HStack(spacing: 8) {
                    if item.canHide {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 36)
                            .contentShape(Rectangle())
                            .help(L10n.tr("drag.to.reorder.within.group"))
                            .accessibilityLabel(L10n.tr("drag.to.reorder", label.text))
                            .onDrag {
                                draggingID = item.id
                                dropTarget = nil
                                store.beginLayoutDrag()
                                return NSItemProvider(object: item.id as NSString)
                            } preview: {
                                Label(label.text, systemImage: "line.3.horizontal")
                                    .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                    } else {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.tertiary).frame(width: 16)
                    }
                    Picker(L10n.tr("visibility"), selection: Binding(
                        get: { store.visibilityMode(for: item) },
                        set: { store.setVisibilityMode($0, for: item) }
                    )) {
                        ForEach(MenuBarVisibilityMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden().frame(width: 116).disabled(!item.canHide)
                    .accessibilityLabel(L10n.tr("visibility.of", label.text))
                    Group {
                        if let image = store.itemImages[item.id] {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else if let icon = store.applicationIcon(for: item) {
                            Image(nsImage: icon).resizable().scaledToFit()
                        } else { Image(systemName: "menubar.rectangle").foregroundStyle(.secondary) }
                    }.frame(width: 80, height: 25)
                        .accessibilityHidden(true)
                        .help(label.text)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(label.title).lineLimit(1)
                        if let subtitle = label.subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label.text)
                    .help(label.text)
                    Spacer(minLength: 0)
                    MenuBarShortcutButton(shortcuts: store.shortcuts, itemID: item.id).frame(width: 160)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
                .background(draggingID == item.id ? Color.accentColor.opacity(0.08) : Color.clear)
                .overlay(alignment: dropTarget?.after == true ? .bottom : .top) {
                    if let target = dropTarget, target.id == item.id {
                        HStack(spacing: 0) {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            Rectangle().fill(Color.accentColor).frame(height: 2)
                        }.allowsHitTesting(false)
                    }
                }
                .onDrop(of: [MenuBarDropTarget.type], delegate: MenuBarRowDropDelegate(
                    item: item, store: store, draggingID: $draggingID, target: $dropTarget
                ))
                .contextMenu {
                    Button(L10n.tr("open.menu")) { store.activate(item) }
                    Button(L10n.tr("move.left")) { store.move(item, direction: -1) }.disabled(!item.canHide)
                    Button(L10n.tr("move.right")) { store.move(item, direction: 1) }.disabled(!item.canHide)
                }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if rows.isEmpty {
                    ToolEmptyState(title: L10n.tr("no.icons.detected.yet"), symbol: "menubar.rectangle",
                                   message: L10n.tr("check.accessibility.and.screen.recording.for.previews")) {
                        Button(L10n.tr("reload")) { store.refresh() }
                    }
                }
            }
            Text(dropTarget.map { target in
                let name = labels[target.id]?.text ?? L10n.tr("target.item")
                return L10n.tr("drop.blue.line.marks.insertion", "\(name)", "\(target.after ? L10n.tr("after") : L10n.tr("before"))")
            } ?? (draggingID == nil ? L10n.tr("drag.the.left.handle.or.right.click.to") : L10n.tr("drop.on.the.upper.or.lower.half.of")))
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }

    private var settings: some View {
        Form {
            Section(L10n.tr("general.settings")) {
                Toggle(L10n.tr("launch.taio.at.login"), isOn: Binding(get: { store.loginEnabled }, set: { store.setLoginEnabled($0) }))
                Toggle(L10n.tr("maintain.icon.visibility.and.order"), isOn: $store.monitorEnabled)
                Text(L10n.tr("menu.bar.changes.revert.when.idle.to.save"))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(L10n.tr("mode"), selection: $store.mode) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.radioGroup)
                Picker(L10n.tr("menu.bar.button.icon"), selection: $store.controlSymbol) {
                    Label(L10n.tr("menu.bar"), systemImage: "menubar.rectangle").tag("menubar.rectangle")
                    Label(L10n.tr("expand.arrow"), systemImage: "chevron.left.chevron.right").tag("chevron.left.chevron.right")
                    Label(L10n.tr("ellipsis"), systemImage: "ellipsis").tag("ellipsis")
                }
                Stepper(L10n.tr("visible.gap.pt", "\(Int(store.gapWidth))"), value: $store.gapWidth, in: 0...80, step: 4)
                Text(L10n.tr("recheck.on.app.or.display.changes.then.every"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.tr("open.panel")) {
                Picker(L10n.tr("open.with"), selection: $store.trigger) {
                    Text(L10n.tr("click.taio.menu.bar.icon")).tag("button")
                    Text(L10n.tr("click.empty.menu.bar.space")).tag("click")
                    Text(L10n.tr("hover.over.empty.space.for.0.5.s")).tag("hover")
                }
                Picker(L10n.tr("position"), selection: $store.displayBarPosition) {
                    ForEach(MenuBarDisplayBarPosition.allCases) { Text($0.title).tag($0) }
                }
                Slider(value: $store.autoHideDelay, in: 0...60, step: 1) {
                    Text(store.autoHideDelay == 0 ? L10n.tr("keep.open") : L10n.tr("wait.for.pointer.s", "\(Int(store.autoHideDelay))"))
                }
                Text(store.autoHideDelay == 0 ? L10n.tr("panel.manual.dismissal") : L10n.tr("panel.hover.dismissal"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section { Button(L10n.tr("show.all.again")) { store.resetLayout() } }
        }.toolForm()
    }
}


private struct MenuBarDropTarget: Equatable {
    static let type = UTType.text
    let id: String
    let after: Bool
}

private struct MenuBarRowDropDelegate: DropDelegate {
    let item: ManagedMenuBarItem
    let store: MenuBarManagerStore
    @Binding var draggingID: String?
    @Binding var target: MenuBarDropTarget?

    private var allowed: Bool {
        guard store.layoutDragActive, let id = draggingID, id != item.id,
              let source = store.items.first(where: { $0.id == id }) else { return false }
        return source.canHide && item.canHide && store.visibilityMode(for: source) == store.visibilityMode(for: item)
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingID != nil && info.hasItemsConforming(to: [MenuBarDropTarget.type])
    }
    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: allowed ? .move : .forbidden)
    }
    private func update(_ info: DropInfo) {
        let next = allowed ? MenuBarDropTarget(id: item.id, after: info.location.y >= 22) : nil
        if next != target { target = next }
    }
    func dropExited(info: DropInfo) {
        if target?.id == item.id { target = nil }
    }
    func performDrop(info: DropInfo) -> Bool {
        guard allowed, let id = draggingID else { target = nil; return false }
        let after = info.location.y >= 22
        store.endLayoutDrag()
        store.reorder(id, relativeTo: item.id, after: after)
        draggingID = nil
        target = nil
        return true
    }
}
