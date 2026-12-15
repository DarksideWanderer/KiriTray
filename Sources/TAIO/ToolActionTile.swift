import SwiftUI

enum ToolStyle {
    static let inset: CGFloat = 20
    static let radius: CGFloat = 12
    static let spacing: CGFloat = 14
    static let control = Color(nsColor: .controlBackgroundColor)
    static let separator = Color(nsColor: .separatorColor).opacity(0.45)
}

extension View {
    func toolSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: ToolStyle.radius, style: .continuous)
        return background(ToolStyle.control, in: shape)
            .overlay { shape.strokeBorder(ToolStyle.separator, lineWidth: 0.7).allowsHitTesting(false) }
    }

    func toolForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    func toolPagePicker() -> some View {
        pickerStyle(.segmented).labelsHidden().frame(maxWidth: 340)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
    }
}

struct ToolGlyph: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: symbol).symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Keep primary actions next to the settings that affect the next operation.
/// Use the same widths, focus rings and hit areas across all launchers.
struct ToolLauncher<Actions: View, Options: View>: View {
    let heading: String
    let hint: String
    @ViewBuilder let actions: Actions
    @ViewBuilder let options: Options

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: ToolStyle.spacing) {
                    Text(heading).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    let layout = proxy.size.width < 595 ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
                    layout { actions }
                    VStack(spacing: 0) { options }.toolSurface()
                    Text(hint).foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
                }
                .frame(maxWidth: 770, alignment: .leading)
                .padding(ToolStyle.inset)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }
}

struct ToolOptionRow<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 19)
            Text(title).fixedSize()
            Spacer(minLength: 4)
            content
        }
        .padding(.horizontal, 15).frame(minHeight: 45)
    }
}

struct ToolActionTile: View {
    let title: String
    let symbol: String
    let detail: String
    var shortcut: String? = nil
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let tint = active ? Color.red : Color.accentColor
        let shape = RoundedRectangle(cornerRadius: ToolStyle.radius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                ToolGlyph(symbol: symbol, tint: tint, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let shortcut {
                    Text(shortcut).font(.callout.monospaced()).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .toolSurface()
            .overlay {
                if enabled && hovering { shape.fill(tint.opacity(0.045)).strokeBorder(tint.opacity(0.5), lineWidth: 1) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title).accessibilityHint(detail)
    }
}

struct ToolEmptyState<Actions: View>: View {
    let title: String
    let symbol: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            ToolGlyph(symbol: symbol, size: 50)
            Text(title).font(.title3.weight(.semibold))
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            HStack(spacing: 10) { actions }.padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ToolEmptyState where Actions == EmptyView {
    init(title: String, symbol: String, message: String = "") {
        self.init(title: title, symbol: symbol, message: message) { EmptyView() }
    }
}

struct QuickSearchHeader<Trailing: View>: View {
    let symbol: String
    let prompt: String
    @Binding var query: String
    let close: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            ToolGlyph(symbol: symbol, size: 26)
            TextField(prompt, text: $query).textFieldStyle(.plain).font(.title3)
            trailing
            Button(L10n.tr("close"), systemImage: "xmark.circle.fill", action: close)
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .frame(width: 22, height: 22).help(L10n.tr("close.esc"))
        }.padding(14)
    }
}
