import Darwin
import Foundation

// Run outside TAIO. Only the specified process is sampled. Excludes child processes.
struct Reading {
    let id: UInt64
    let instant: UInt64
    let cpu: UInt64
    let wakeups: UInt64
    let memory: Double

    init?(_ pid: pid_t) {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return nil }
        id = info.ri_proc_start_abstime
        instant = DispatchTime.now().uptimeNanoseconds
        cpu = info.ri_user_time + info.ri_system_time
        wakeups = info.ri_interrupt_wkups
        memory = Double(info.ri_phys_footprint) / 1_048_576
    }
}

guard CommandLine.arguments.count == 4,
      let pid = Int32(CommandLine.arguments[1]), pid > 0,
      let seconds = Int(CommandLine.arguments[2]), seconds > 0,
      let interval = Int(CommandLine.arguments[3]), interval > 0 else {
    fputs("Usage: ProcessUsageProbe PID DURATION_SECONDS INTERVAL_SECONDS\n", stderr); exit(2)
}
guard let first = Reading(pid) else { perror("proc_pid_rusage"); exit(1) }
var timebase = mach_timebase_info_data_t()
guard mach_timebase_info(&timebase) == KERN_SUCCESS else { exit(1) }
let toNS = Double(timebase.numer) / Double(timebase.denom)
var previous = first
var memory = [first.memory]
func usage(_ sample: Reading, since reference: Reading) -> Double {
    Double(sample.cpu - reference.cpu) * toNS * 100 / Double(sample.instant - reference.instant)
}
print("elapsed_s,footprint_MiB,CPU_pct_one_core,interrupt_wakeups")
print(String(format: "0,%.3f,,", first.memory))
fflush(stdout)
while true {
    let elapsed = Double(previous.instant - first.instant) / 1e9
    guard elapsed < Double(seconds) else { break }
    Thread.sleep(forTimeInterval: min(Double(interval), Double(seconds) - elapsed))
    guard let sample = Reading(pid), sample.id == first.id else {
        fputs("Process exited or changed identity. Discard this run.\n", stderr); exit(1)
    }
    memory.append(sample.memory)
    print(String(format: "%.3f,%.3f,%.4f,%llu", Double(sample.instant - first.instant) / 1e9,
                 sample.memory, usage(sample, since: previous), sample.wakeups - previous.wakeups))
    fflush(stdout)
    previous = sample
}
memory.sort()
let median = (memory[(memory.count - 1)/2] + memory[memory.count/2])/2
print(String(format: "# PID=%d median_MiB=%.3f sampled_max_MiB=%.3f mean_CPU_pct=%.4f interrupt_wakeups=%llu",
             pid, median, memory.last!, usage(previous, since: first), previous.wakeups - first.wakeups))
