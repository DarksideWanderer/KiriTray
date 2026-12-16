import ImageIO
import SwiftUI

/// Only for TAIO's private clipboard and pin PNGs. Keep the full-size image out
/// of the browsing path. Serial decoding bounds transient memory on fast scroll.
actor FilePreviewDecoder {
    static let shared = FilePreviewDecoder()

    func read(_ url: URL, maxPixels: Int, adaptToHeight: Bool = false) -> CGImage? {
        guard !Task.isCancelled, url.isFileURL, maxPixels > 0 else { return nil }
        return autoreleasepool {
            guard let input = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary), !Task.isCancelled else { return nil }
            // For long screenshots spend the same pixel budget on a taller,
            // narrower bitmap. Cap the long side even for extreme aspect ratios.
            var limit = maxPixels
            if adaptToHeight,
               let info = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
               let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
               let height = info[kCGImagePropertyPixelHeight] as? Int, height > width * 2 {
                limit = Int(Double(maxPixels) * min(4, sqrt(Double(height) / Double(width))))
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary)
        }
    }
}

struct FilePreview: View {
    enum Mode { case fit, fill, thumbnail, expanded }

    let url: URL
    let maxPixels: Int
    var mode: Mode = .fit

    @State private var result: (url: URL, image: CGImage?)?

    var body: some View {
        Group {
            if let result, result.url == url {
                if let image = result.image {
                    let content = Image(decorative: image, scale: 1).resizable()
                    let tall = image.height > 2 * image.width
                    if mode == .expanded && tall {
                        ScrollView(.vertical) { content.scaledToFit() }
                    } else if mode == .thumbnail && tall {
                        GeometryReader { proxy in
                            content.scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                                .clipped()
                        }
                    } else {
                        content.aspectRatio(contentMode: mode == .fill ? .fill : .fit)
                    }
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.tr("original.image.unavailable"))
                }
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            let image = await FilePreviewDecoder.shared.read(url, maxPixels: maxPixels,
                                                             adaptToHeight: mode == .thumbnail || mode == .expanded)
            guard !Task.isCancelled else { return }
            result = (url, image)
        }
        .onDisappear { result = nil }
    }
}
