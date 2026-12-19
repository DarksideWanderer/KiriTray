import Foundation

/// Presentation only. The original window title and ID still identify saved
/// visibility, shortcuts and ordering.
struct MenuBarItemLabel: Hashable {
    let title: String
    let subtitle: String?

    var text: String {
        subtitle.map { "\(title) · \($0)" } ?? title
    }

    /// Use the full live inventory, even for the strip that only shows hidden
    /// icons. Dragging or changing visibility must not swap their numbers.
    static func labels(for items: [ManagedMenuBarItem]) -> [String: Self] {
        var labels: [String: Self] = [:]
        for (label, matches) in Dictionary(grouping: items, by: \.displayLabel) {
            if matches.count == 1 {
                labels[matches[0].id] = label
                continue
            }
            let ordered = matches.sorted {
                $0.id.compare($1.id, options: [.numeric, .forcedOrdering]) == .orderedAscending
            }
            for (index, item) in ordered.enumerated() {
                labels[item.id] = Self(title: "\(label.title) \(index + 1)", subtitle: label.subtitle)
            }
        }
        return labels
    }
}

extension ManagedMenuBarItem {
    var displayLabel: MenuBarItemLabel {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "TimeMachineMenuExtra.TMMenuExtraHost" {
            return MenuBarItemLabel(title: "Time Machine", subtitle: nil)
        }
        let owner = canHide ? applicationName : L10n.tr("system.fixed", applicationName)
        let suffix = name.dropFirst("Item-".count)
        let isNumbered = name.prefix("Item-".count).lowercased() == "item-" &&
            !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
        if name.isEmpty || isNumbered || name.caseInsensitiveCompare(applicationName) == .orderedSame {
            return MenuBarItemLabel(title: owner, subtitle: nil)
        }
        return MenuBarItemLabel(title: name, subtitle: owner)
    }
}
