import AppKit
import ImageIO

// Inspect only the known image produced by the UI smoke test; no UI automation.
let arguments = Array(CommandLine.arguments.dropFirst())
let data: Data?
if arguments == ["--clipboard"] || (arguments.count == 3 && arguments[0] == "--clipboard" && arguments[1] == "--export") { data = NSPasteboard.general.data(forType: .png) }
else if arguments.count == 1 { data = try? Data(contentsOf: URL(fileURLWithPath: arguments[0])) }
else { data = nil }
guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fputs("No readable PNG image\n", stderr); exit(1)
}
let metadata: [String: Any] = ["width": image.width, "height": image.height, "bytes": data.count,
                             "source": arguments.first == "--clipboard" ? "clipboardPNG" : "filePNG"]
print(String(decoding: try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]), as: UTF8.self))
if arguments.count == 3 { try data.write(to: URL(fileURLWithPath: arguments[2]), options: .withoutOverwriting) }
