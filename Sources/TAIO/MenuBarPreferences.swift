import SwiftUI

enum TAIMenuBarDisplayMode: String, CaseIterable, Identifiable {
    case iconOnly
    case cpu
    case memory
    case network
    case disk
    case battery
    case combined

    var id: String { rawValue }
    var title: String {
        switch self {
        case .iconOnly: "仅图标"
        case .cpu: "CPU"
        case .memory: "内存"
        case .network: "网络"
        case .disk: "磁盘"
        case .battery: "电池"
        case .combined: "组合摘要"
        }
    }
}

@MainActor
final class MenuBarPreferences: ObservableObject {
    @Published var displayMode: TAIMenuBarDisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "TAIO.MenuBar.displayMode") }
    }

    init() {
        displayMode = TAIMenuBarDisplayMode(
            rawValue: UserDefaults.standard.string(forKey: "TAIO.MenuBar.displayMode") ?? ""
        ) ?? .cpu
    }
}
