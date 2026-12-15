import Darwin
import Foundation

/// Measures only the result tree and release path. No disk content is scanned.
@main
struct DiskResultBenchmark {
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
    static func main() async throws {
        let count = 100_000
        let scanner = DiskScanner { directory in
            let children = (0..<count).map { index in
                DiskNode(url: directory.appendingPathComponent("item-\(index).txt", isDirectory: false),
                         logicalSize: 1, allocatedSize: 4_096, modifiedAt: nil, isDirectory: false, children: [])
            }
            return (DiskNode(url: directory, logicalSize: Int64(count), allocatedSize: Int64(count * 4_096),
                             modifiedAt: nil, isDirectory: true, children: children), 0)
        }
        print("synthetic_files=\(count) baseline_MiB=\(footprintMiB())")
        for round in 1...3 {
            scanner.scan(URL(fileURLWithPath: "/synthetic/round-\(round)", isDirectory: true))
            while scanner.isScanning { try await Task.sleep(for: .milliseconds(10)) }
            precondition(scanner.root?.children.count == count)
            weak var tree = scanner.root
            let loaded = footprintMiB()
            let start = DispatchTime.now().uptimeNanoseconds
            scanner.clearResult()
            let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .seconds(1))
            precondition(tree == nil && scanner.root == nil && scanner.selectedNode == nil)
            print("round=\(round) loaded_MiB=\(loaded) after_1s_MiB=\(footprintMiB()) clear_ms=\(duration)")
        }
    }
}
