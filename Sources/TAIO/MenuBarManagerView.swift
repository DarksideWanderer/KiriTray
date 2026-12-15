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
            let main = NSMenuItem(title: "打开 TAIO 主窗口", action: #selector(openMain), keyEquivalent: "")
            main.image = MenuIcon.main.image
            main.target = self; menu.addItem(main)
            menu.addItem(.separator())
            let toggle = NSMenuItem(title: store.monitorEnabled ? "暂停自动维护" : "继续自动维护", action: #selector(toggleMonitor), keyEquivalent: "")
            toggle.image = store.monitorEnabled ? MenuIcon.pause.image : MenuIcon.resume.image
            toggle.target = self; menu.addItem(toggle)
            let expand = NSMenuItem(title: "展开隐藏图标", action: #selector(expand), keyEquivalent: "")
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
            Picker("菜单栏管理", selection: $tab) {
                Text("图标布局").tag(0)
                Text("通用设置").tag(1)
            }.toolPagePicker()
            Divider()
            PermissionInlineBanner(permission: .accessibility, title: "菜单栏管理需要辅助功能权限", detail: "用于维护图标顺序及打开隐藏项目。")
            PermissionInlineBanner(permission: .screenRecording, title: "图标预览需要屏幕录制权限", detail: "用于获取并缓存菜单栏图标。")
            if tab == 0 {
                layout
                    .onAppear { store.startInspectorRefresh() }
                    .onDisappear { store.stopInspectorRefresh() }
            } else { settings }
            Divider()
            HStack {
                Label(store.monitorEnabled ? store.supervisionStatus : "自动维护已暂停", systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                Text("\(store.items.count) 个项目")
            }.font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .onDisappear { store.endLayoutDrag() }
        .navigationTitle(AppSection.menuBar.title)
        .toolbar {
            Button("展开隐藏图标") { store.showAggregationPanel() }
            Button { store.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
        }
        .onChange(of: store.layoutDragActive) { _, active in
            if !active { draggingID = nil; dropTarget = nil }
        }
        .alert("菜单栏管理", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "line.3.horizontal").hidden().frame(width: 16)
                Text("显示方式").frame(width: 116)
                Text("图标与应用").frame(maxWidth: .infinity, alignment: .leading)
                Text("快捷键").frame(width: 160)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 10)
            List(store.orderedItems) { item in
                HStack(spacing: 8) {
                    if item.canHide {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 36)
                            .contentShape(Rectangle())
                            .help("拖动调整组内顺序")
                            .accessibilityLabel("拖动排列 \(item.applicationName)")
                            .onDrag {
                                draggingID = item.id
                                dropTarget = nil
                                store.beginLayoutDrag()
                                return NSItemProvider(object: item.id as NSString)
                            } preview: {
                                Label(item.applicationName, systemImage: "line.3.horizontal")
                                    .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                    } else {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.tertiary).frame(width: 16)
                    }
                    Picker("显示方式", selection: Binding(
                        get: { store.visibilityMode(for: item) },
                        set: { store.setVisibilityMode($0, for: item) }
                    )) {
                        ForEach(MenuBarVisibilityMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden().frame(width: 116).disabled(!item.canHide)
                    .accessibilityLabel("\(item.applicationName) 的显示方式")
                    Group {
                        if let image = store.itemImages[item.id] {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else if let icon = store.applicationIcon(for: item) {
                            Image(nsImage: icon).resizable().scaledToFit()
                        } else { Image(systemName: "menubar.rectangle").foregroundStyle(.secondary) }
                    }.frame(width: 80, height: 25)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).lineLimit(1)
                        Text(item.canHide ? item.applicationName : "\(item.applicationName) · 系统固定项目")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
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
                    Button("打开菜单") { store.activate(item) }
                    Button("向左移动") { store.move(item, direction: -1) }.disabled(!item.canHide)
                    Button("向右移动") { store.move(item, direction: 1) }.disabled(!item.canHide)
                }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if store.orderedItems.isEmpty {
                    ToolEmptyState(title: "暂未读取到菜单栏图标", symbol: "menubar.rectangle",
                                   message: "请检查辅助功能权限，图标预览还需要屏幕录制权限。") {
                        Button("重新读取") { store.refresh() }
                    }
                }
            }
            Text(dropTarget.map { target in
                let name = store.items.first(where: { $0.id == target.id })?.applicationName ?? "目标项目"
                return "松开放到“\(name)”\(target.after ? "之后" : "之前") · 蓝线为插入位置"
            } ?? (draggingID == nil ? "拖动左侧手柄或右键调整组内顺序。显示组越靠下，图标越靠右。" : "拖到同组项目的上半行或下半行选择位置。系统固定项目无法移动。"))
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }

    private var settings: some View {
        Form {
            Section("通用设置") {
                Toggle("登录时启动 TAIO", isOn: Binding(get: { store.loginEnabled }, set: { store.setLoginEnabled($0) }))
                Toggle("持续维护图标状态和顺序", isOn: $store.monitorEnabled)
                Text("开启后，在系统菜单栏拖动的图标会在空闲时恢复。要保存新顺序，请在 TAIO 的图标布局中调整。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("模式", selection: $store.mode) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.radioGroup)
                Picker("菜单栏按钮图标", selection: $store.controlSymbol) {
                    Label("菜单栏", systemImage: "menubar.rectangle").tag("menubar.rectangle")
                    Label("展开箭头", systemImage: "chevron.left.chevron.right").tag("chevron.left.chevron.right")
                    Label("省略号", systemImage: "ellipsis").tag("ellipsis")
                }
                Stepper("显示区间隙：\(Int(store.gapWidth)) 点", value: $store.gapWidth, in: 0...80, step: 4)
                Text("应用或屏幕变化时复查布局，稳定后每 30 秒检查一次。只有打开图标布局或浮窗时才更新预览。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("展开浮窗") {
                Picker("打开方式", selection: $store.trigger) {
                    Text("点击 TAIO 菜单栏图标").tag("button")
                    Text("点击菜单栏空白处").tag("click")
                    Text("悬停菜单栏空白处 0.5 秒").tag("hover")
                }
                Picker("位置", selection: $store.displayBarPosition) {
                    ForEach(MenuBarDisplayBarPosition.allCases) { Text($0.title).tag($0) }
                }
                Slider(value: $store.autoHideDelay, in: 0...60, step: 1) {
                    Text(store.autoHideDelay == 0 ? "不自动关闭" : "\(Int(store.autoHideDelay)) 秒后自动关闭")
                }
                Text("鼠标停留在浮窗内时不会自动关闭。菜单栏按钮始终可以展开隐藏图标。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section { Button("全部恢复显示") { store.resetLayout() } }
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
