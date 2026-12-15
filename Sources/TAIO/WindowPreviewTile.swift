import AppKit
import SwiftUI

/// Both switchers present a single action: choose a specific window.
struct WindowPreviewTile: View {
    let title: String
    let app: String
    let pid: pid_t
    let number: CGWindowID?
    let size: CGSize
    var selected = false
    var allowsPreview = true
    var showsTitle = true
    var showsIcon = true
    let choose: () -> Void
    @State private var image: NSImage?
    @State private var hovered = false

    private var icon: NSImage {
        NSRunningApplication(processIdentifier: pid)?.icon ?? NSImage(named: NSImage.applicationIconName)!
    }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 5) {
                if showsTitle {
                    HStack(spacing: 6) {
                        if showsIcon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                        Text(title.isEmpty ? app : title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 3)
                    .frame(height: 17)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(.black.opacity(0.055))
                    if allowsPreview, let image {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(nsImage: icon).resizable().frame(width: 46, height: 46)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .frame(width: size.width)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(selected ? 0.19 : hovered ? 0.1 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor.opacity(selected ? 1 : hovered ? 0.7 : 0), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(L10n.tr("switch.to") + (title.isEmpty ? app : title))
        .task(id: "\(pid):\(number ?? 0):\(allowsPreview)") {
            image = nil
            guard allowsPreview, let number else { return }
            let snapshot = await WindowPreviews.shared.image(windowID: number, pid: pid)
            if !Task.isCancelled { image = snapshot }
        }
    }
}
