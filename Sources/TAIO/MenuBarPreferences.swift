import SwiftUI

enum TAIMenuBarDisplayMode: String, CaseIterable, Identifiable {
    case iconOnly
    case cpu
    case temperature
    case memory
    case network
    case disk
    case battery
    case combined

    var id: String { rawValue }
    var title: String {
        switch self {
        case .iconOnly: L10n.tr("icon.only")
        case .cpu: L10n.tr("monitor.cpu.and.temperature")
        case .temperature: L10n.tr("monitor.cpu.temperature")
        case .memory: L10n.tr("memory")
        case .network: L10n.tr("network")
        case .disk: L10n.tr("disk")
        case .battery: L10n.tr("battery")
        case .combined: L10n.tr("summary")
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
