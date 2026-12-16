import SwiftUI

/// Browsing available tools should not start scans or subscribe to live data.
struct OverviewView: View {
    @Binding var selection: AppSection?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let count = width >= 1_040 ? 4 : (width >= 830 ? 3 : (width >= 550 ? 2 : 1))
            OverviewGrid(selection: $selection, columnCount: count)
        }
    }
}

// The sidebar changes the available width on every animation frame. Reuse
// the same grid until the number of columns actually changes.
private struct OverviewGrid: View {
    @Binding var selection: AppSection?
    let columnCount: Int

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(ToolGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(group.sections) { section in
                                ToolCard(section: section, selection: $selection)
                            }
                        }
                    }
                }
            }
            .padding(ToolStyle.inset)
        }
    }
}

private struct ToolCard: View {
    let section: AppSection
    @Binding var selection: AppSection?
    @State private var hovered = false

    var body: some View {
        Button { selection = section } label: {
            HStack(spacing: 10) {
                ToolGlyph(symbol: section.symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.title).font(.headline)
                    Text(section.detail)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .toolSurface()
            .overlay {
                RoundedRectangle(cornerRadius: ToolStyle.radius, style: .continuous)
                    .strokeBorder(hovered ? Color.accentColor.opacity(0.55) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
