// Read-only comparison of the old full scan and the production drag query.
// Compile together with Sources/TAIO/MenuBarWindowQuery.swift.
import AppKit
import Darwin

@main
enum MenuBarWindowBenchmark {
    private static func list() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    static func main() {
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "com.darkside.TAIO")
        let windows = list()
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.better365.iBarPro").isEmpty,
              instances.count == 1, let pid = instances.first?.processIdentifier,
              let id = windows.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? Int32) == pid &&
                  ($0[kCGWindowLayer as String] as? Int32) == CGWindowLevelForKey(.statusWindow)
              })?[kCGWindowNumber as String] as? UInt32 else {
            print("Expected one TAIO instance with a status item and no iBar Pro")
            exit(2)
        }
        func scan() -> CGRect? {
            guard let window = list().first(where: {
                ($0[kCGWindowNumber as String] as? UInt32) == id &&
                ($0[kCGWindowOwnerPID as String] as? Int32) == pid
            }), let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        func single() -> CGRect? { MenuBarWindowQuery.frame(for: id, owner: pid) }
        guard let reference = scan(), single() == reference,
              MenuBarWindowQuery.frame(for: id, owner: -1) == nil else { exit(3) }
        print("windows=\(windows.count) samples=40 per method per round")
        func measure(_ name: String, _ query: () -> CGRect?) {
            var samples = [Double]()
            let startCPU = clock()
            for _ in 0..<40 {
                autoreleasepool {
                    let start = DispatchTime.now().uptimeNanoseconds
                    guard query() == reference else {
                        print("Status item changed during measurement, retry when stable")
                        exit(4)
                    }
                    samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                }
            }
            let cpu = Double(clock() - startCPU) * 1000 / Double(CLOCKS_PER_SEC)
            samples.sort()
            print(name, String(format: "p50_ms=%.3f p95_ms=%.3f cpu_ms=%.3f", samples[19], samples[37], cpu))
        }
        for round in 1...3 {
            print("round=\(round)")
            if round.isMultiple(of: 2) {
                measure("single", single)
                measure("scan", scan)
            } else {
                measure("scan", scan)
                measure("single", single)
            }
        }
    }
}
