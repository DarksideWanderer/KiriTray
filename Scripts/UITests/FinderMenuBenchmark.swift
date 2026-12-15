import AppKit

/// Isolated menu construction only. No Finder, global input or actual file access.
@main
struct FinderMenuBenchmark {
    private static func footprintMiB() -> Double {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(result == 0)
        return Double(info.ri_phys_footprint) / 1_048_576
    }

    @MainActor
    static func main() {
        let target = NSObject()
        let registry = FinderMenuActionRegistry()
        let config = FinderMenuConfiguration(token: "benchmark", roots: ["/tmp"], directories: (0..<10).map {
            .init(id: String($0), name: "目录 \($0)", path: "/tmp/dir-\($0)")
        })
        print("initial_MiB=\(footprintMiB())")
        for count in [1, 128] {
            let request = FinderMenuRequest(token: config.token, action: "settings", directory: "/tmp",
                                            selected: (0..<count).map { "/tmp/TAIO 测试目录/sample-\($0).txt" })
            var times = [Double]()
            var payloadBytes = 0
            for iteration in 0..<110 {
                autoreleasepool {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let menu = FinderContextMenu.make(context: request, configuration: config, target: target,
                                                      selector: NSSelectorFromString("performAction:"), registry: registry)
                    let duration = DispatchTime.now().uptimeNanoseconds - start
                    if iteration >= 10 { times.append(Double(duration) / 1_000_000) }
                    if iteration == 0 {
                        print("selected=\(count) first_ms=\(Double(duration) / 1_000_000)")
                        payloadBytes = payload(in: menu)
                    }
                    precondition(registry.request(for: menu.items[0].submenu!.items[0].tag)?.action == "newFile")
                }
            }
            times.sort()
            print("after_110_MiB=\(footprintMiB())")
            print("selected=\(count) n=\(times.count) p50_ms=\(times[49]) p95_ms=\(times[94]) representedObject_bytes=\(payloadBytes)")
        }
    }

    @MainActor
    private static func payload(in menu: NSMenu) -> Int {
        menu.items.reduce(0) { sum, item in
            let nested = item.submenu.map { payload(in: $0) } ?? 0
            return sum + ((item.representedObject as? Data)?.count ?? 0) + nested
        }
    }
}
