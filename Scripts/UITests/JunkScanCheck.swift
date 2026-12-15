import Foundation
@testable import TAIO

// Stress only a disposable folder. No real Trash action or user library access.
let fm = FileManager.default
let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: folder) }
let small = Data(repeating: 0x42, count: 2048)
for n in 0..<10_000 {
    let file = folder.appending(path: "file-\(n).\(n.isMultiple(of: 2) ? "log" : "tmp")")
    try small.write(to: file)
}
try Data(repeating: 0x23, count: 1_048_576).write(to: folder.appending(path: "largest.log.1"))
try small.write(to: folder.appending(path: "document.md"))
let roots = [JunkScanner.Root(url: folder, kind: nil)]
let cutoff = Date().addingTimeInterval(1)
let begin = ContinuousClock.now
let first = try JunkScanner.scan(roots: roots, cutoff: cutoff)
print("Scanned \(first.scanned), retained \(first.items.count), matches \(first.matches), took \(begin.duration(to: .now))")
guard first.truncated, first.items.count == 5000, first.matches == 10001,
      first.items.first?.url.lastPathComponent == "largest.log.1" else { throw CocoaError(.fileReadCorruptFile) }
let second = try JunkScanner.scan(roots: roots, cutoff: cutoff, limit: 20000)
let filtered = try JunkScanner.scan(roots: roots, cutoff: cutoff, minimumBytes: 1_048_576, kinds: [.log])
guard !second.truncated, second.items.count == 10001, second.totalBytes == first.totalBytes,
      filtered.matches == 1, second.counts[.log] == 5001, second.counts[.temporary] == 5000,
      !second.items.contains(where: { $0.url.lastPathComponent == "document.md" }) else { throw CocoaError(.fileReadCorruptFile) }
print("Expanded \(second.items.count), matching bytes \(second.totalBytes), >=1 MiB logs \(filtered.matches). Original document excluded.")
