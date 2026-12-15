import ImageIO
import SwiftUI

/// Only for TAIO's private clipboard and pin PNGs. Keep the full-size image out
/// of the browsing path. Serial decoding bounds transient memory on fast scroll.
actor FilePreviewDecoder {
    static let shared = FilePreviewDecoder()

    func read(_ url: URL, maxPixels: Int) -> CGImage? {
        guard !Task.isCancelled, url.isFileURL, maxPixels > 0 else { return nil }
        return autoreleasepool {
            guard let input = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary), !Task.isCancelled else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary)
        }
    }
}

struct FilePreview: View {
    let url: URL
    let maxPixels: Int
    var mode: ContentMode = .fit

    @State private var result: (url: URL, image: CGImage?)?

    var body: some View {
        Group {
            if let result, result.url == url {
                if let image = result.image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: mode)
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.tr("original.image.unavailable"))
                }
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            let image = await FilePreviewDecoder.shared.read(url, maxPixels: maxPixels)
            guard !Task.isCancelled else { return }
            result = (url, image)
        }
        .onDisappear { result = nil }
    }
}
