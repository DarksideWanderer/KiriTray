import Foundation
import Darwin
import IOKit
import IOKit.ps
import IOBluetooth
import CoreBluetooth
import Metal

struct SystemSample: Identifiable {
    let id = UUID()
    let date: Date
    let cpu: Double
    let gpu: Double?
    let memory: Double
    let download: Int64
    let upload: Int64
    let diskRead: Int64
    let diskWrite: Int64
}

struct BatterySnapshot: Sendable {
    var level: Double = 0
    var isCharging = false
    var isPresent = false
}

struct BluetoothDeviceSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isConnected: Bool
}

struct CPUTicks: Equatable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64

    static func usage(from previous: CPUTicks, to current: CPUTicks) -> (user: Double, system: Double, idle: Double) {
        func delta(_ new: UInt64, _ old: UInt64) -> UInt64 { new >= old ? new - old : 0 }
        let user = delta(current.user, previous.user) + delta(current.nice, previous.nice)
        let system = delta(current.system, previous.system)
        let idle = delta(current.idle, previous.idle)
        let total = user + system + idle
        guard total > 0 else { return (0, 0, 1) }
        return (Double(user) / Double(total), Double(system) / Double(total), Double(idle) / Double(total))
    }
}

struct MemoryPageCounts {
    let internalPages: UInt64
    let purgeablePages: UInt64
    let wiredPages: UInt64
    let compressedPages: UInt64
    let inactivePages: UInt64
    let freePages: UInt64
    let speculativePages: UInt64
}

struct MemoryBreakdown {
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64
    let available: UInt64
    let used: UInt64

    static func calculate(total: UInt64, pageSize: UInt64, counts: MemoryPageCounts) -> MemoryBreakdown {
        let appPages = counts.internalPages >= counts.purgeablePages
            ? counts.internalPages - counts.purgeablePages
            : 0
        let app = appPages.multipliedReportingOverflow(by: pageSize).partialValue
        let wired = counts.wiredPages.multipliedReportingOverflow(by: pageSize).partialValue
        let compressed = counts.compressedPages.multipliedReportingOverflow(by: pageSize).partialValue
        let cachedPages = counts.inactivePages + counts.purgeablePages + counts.speculativePages
        let cached = cachedPages.multipliedReportingOverflow(by: pageSize).partialValue
        let used = min(total, app &+ wired &+ compressed)
        return MemoryBreakdown(
            app: min(app, total),
            wired: min(wired, total),
            compressed: min(compressed, total),
            cached: min(cached, total),
            available: total - used,
            used: used
        )
    }
}

/// Only request the readings used by the current consumers. A label alone
/// must not load Metal, enumerate Bluetooth devices or populate every chart.
struct MetricDemand: OptionSet, Sendable {
    let rawValue: Int
    static let cpu = Self(rawValue: 1 << 0)
    static let memory = Self(rawValue: 1 << 1)
    static let network = Self(rawValue: 1 << 2)
    static let diskIO = Self(rawValue: 1 << 3)
    static let capacity = Self(rawValue: 1 << 4)
    static let battery = Self(rawValue: 1 << 5)
    static let details = Self(rawValue: 1 << 6)
    static let temperature = Self(rawValue: 1 << 7)
    static let dashboard: Self = [.cpu, .memory, .network, .diskIO, .temperature]
    static let full: Self = [.dashboard, .capacity, .battery, .details]

    static func label(_ mode: TAIMenuBarDisplayMode) -> Self {
        switch mode {
        case .iconOnly: []
        case .cpu: [.cpu, .temperature]
        case .temperature: .temperature
        case .memory: .memory
        case .combined: [.cpu, .memory, .temperature]
        case .network: .network
        case .disk: .capacity
        case .battery: .battery
        }
    }

    var interval: TimeInterval? {
        if isEmpty { return nil }
        if self == .temperature { return 4 }
        return isDisjoint(with: .dashboard) ? 15 : 2
    }
}

@MainActor
final class SystemMonitorService: ObservableObject {
    @Published private(set) var snapshot = SystemMetricsSnapshot()
    private(set) var samples: [SystemSample] = []
    private(set) lazy var gpuName = MTLCreateSystemDefaultDevice()?.name
    let processorName = SystemMetricsCollector.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
    let modelName = SystemMetricsCollector.sysctlString("hw.model") ?? "Mac"
    let coreCount = ProcessInfo.processInfo.processorCount
    var systemUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var timer: Timer?
    private let collector = SystemMetricsCollector()
    private var sampling = false
    private var menuMode = TAIMenuBarDisplayMode.iconOnly
    private var dashboardVisible = false
    private var detailsVisible = false
    private(set) var demand: MetricDemand = []

    deinit { timer?.invalidate() }

    func setMenuMode(_ mode: TAIMenuBarDisplayMode) {
        menuMode = mode
        updateDemand()
    }

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        updateDemand()
    }

    func setDetailsVisible(_ visible: Bool) {
        detailsVisible = visible
        updateDemand()
    }

    private func updateDemand() {
        var next = MetricDemand.label(menuMode)
        if dashboardVisible { next.formUnion(.dashboard) }
        if detailsVisible { next.formUnion(.full) }
        guard next != demand else { return }
        demand = next
        timer?.invalidate()
        timer = nil
        guard let interval = next.interval else { return }
        collect(next)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.collect(self.demand)
            }
        }
        timer?.tolerance = interval * 0.1
    }

    func sample() { collect(.full) }

    private func collect(_ requested: MetricDemand) {
        guard !sampling, !requested.isEmpty else { return }
        sampling = true
        Task {
            let value = await collector.sample(requested)
            sampling = false
            // A page can open while a cheaper label sample is in flight.
            // Merge repeated changes into just one sample of the latest demand.
            if !requested.isSuperset(of: demand) {
                collect(demand)
                return
            }
            if requested.contains(.dashboard) {
                let now = Date()
                if let last = samples.last, now.timeIntervalSince(last.date) > 6 { samples.removeAll() }
                samples.append(SystemSample(
                    date: now, cpu: value.cpuUsage, gpu: value.gpuUsage, memory: value.memoryUsage,
                    download: value.downloadRate, upload: value.uploadRate,
                    diskRead: value.diskReadRate, diskWrite: value.diskWriteRate
                ))
                if samples.count > 90 { samples.removeFirst(samples.count - 90) }
            }
            snapshot = value
        }
    }
}

struct SystemMetricsSnapshot: Sendable {
    var cpuUsage = 0.0
    var cpuUser = 0.0
    var cpuSystem = 0.0
    var cpuIdle = 1.0
    var memoryUsage = 0.0
    var memoryUsed: UInt64 = 0
    var memoryApp: UInt64 = 0
    var memoryWired: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryCached: UInt64 = 0
    var memoryAvailable: UInt64 = 0
    var memoryTotal = ProcessInfo.processInfo.physicalMemory
    var diskUsed: Int64 = 0
    var diskTotal: Int64 = 0
    var diskReadRate: Int64 = 0
    var diskWriteRate: Int64 = 0
    var downloadRate: Int64 = 0
    var uploadRate: Int64 = 0
    var localIPAddress = "—"
    var battery = BatterySnapshot()
    var bluetoothDevices: [BluetoothDeviceSnapshot] = []
    var temperatures = TemperatureReadings()
    var gpuUsage: Double?
    var loadAverages: [Double] = [0, 0, 0]
}

actor SystemMetricsCollector {
    var cpuUsage = 0.0
    var cpuUser = 0.0
    var cpuSystem = 0.0
    var cpuIdle = 1.0
    var memoryUsage = 0.0
    var memoryUsed: UInt64 = 0
    var memoryApp: UInt64 = 0
    var memoryWired: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryCached: UInt64 = 0
    var memoryAvailable: UInt64 = 0
    var memoryTotal = ProcessInfo.processInfo.physicalMemory
    var diskUsed: Int64 = 0
    var diskTotal: Int64 = 0
    var diskReadRate: Int64 = 0
    var diskWriteRate: Int64 = 0
    var downloadRate: Int64 = 0
    var uploadRate: Int64 = 0
    var localIPAddress = "—"
    var battery = BatterySnapshot()
    var bluetoothDevices: [BluetoothDeviceSnapshot] = []
    private var sensors = TemperatureSensors()
    var loadAverages: [Double] = [0, 0, 0]
    private var previousCPUTicks: CPUTicks?
    private var previousNetwork: (received: UInt64, sent: UInt64, date: Date)?
    private var previousDiskIO: (read: UInt64, written: UInt64, date: Date)?
    private var lastSlowRead = Date.distantPast
    private var lastCapacityRead = Date.distantPast
    private var lastBatteryRead = Date.distantPast
    private var lastSample = Date.distantPast

    func sample(_ demand: MetricDemand) -> SystemMetricsSnapshot {
        let now = Date()
        // A long pause invalidates the deltas used for instantaneous rates.
        if !demand.contains(.cpu) || now.timeIntervalSince(lastSample) > 6 {
            previousCPUTicks = nil
            cpuUsage = 0; cpuUser = 0; cpuSystem = 0; cpuIdle = 1
        }
        if !demand.contains(.network) || now.timeIntervalSince(lastSample) > 6 {
            previousNetwork = nil
            downloadRate = 0; uploadRate = 0
        }
        if !demand.contains(.diskIO) || now.timeIntervalSince(lastSample) > 6 {
            previousDiskIO = nil
            diskReadRate = 0; diskWriteRate = 0
        }
        lastSample = now
        if demand.contains(.cpu) { readCPU() }
        if demand.contains(.memory) { readMemory() }
        if demand.contains(.diskIO) { readDiskIO() }
        if demand.contains(.network) { readNetwork() }
        if demand.contains(.details) { readLoadAverage() }
        if demand.contains(.capacity), demand.isDisjoint(with: .dashboard) || now.timeIntervalSince(lastCapacityRead) >= 15 {
            readDiskCapacity()
            lastCapacityRead = now
        }
        if demand.contains(.battery), demand.isDisjoint(with: .dashboard) || now.timeIntervalSince(lastBatteryRead) >= 15 {
            battery = readBattery()
            lastBatteryRead = now
        }
        if demand.contains(.details), now.timeIntervalSince(lastSlowRead) >= 15 {
            bluetoothDevices = Self.readBluetoothDevices()
            lastSlowRead = Date()
        }
        return SystemMetricsSnapshot(
            cpuUsage: cpuUsage,
            cpuUser: cpuUser,
            cpuSystem: cpuSystem,
            cpuIdle: cpuIdle,
            memoryUsage: memoryUsage,
            memoryUsed: memoryUsed,
            memoryApp: memoryApp,
            memoryWired: memoryWired,
            memoryCompressed: memoryCompressed,
            memoryCached: memoryCached,
            memoryAvailable: memoryAvailable,
            memoryTotal: memoryTotal,
            diskUsed: diskUsed,
            diskTotal: diskTotal,
            diskReadRate: diskReadRate,
            diskWriteRate: diskWriteRate,
            downloadRate: downloadRate,
            uploadRate: uploadRate,
            localIPAddress: localIPAddress,
            battery: battery,
            bluetoothDevices: bluetoothDevices,
            temperatures: demand.contains(.temperature) ? sensors.read(extras: demand.contains(.dashboard)) : .init(),
            gpuUsage: demand.contains(.details) ? Self.readGPUUsage() : nil,
            loadAverages: loadAverages
        )
    }

    private func readCPU() {
        var cpuInfo: processor_info_array_t?
        var cpuCount: natural_t = 0
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &infoCount)
        guard result == KERN_SUCCESS, let cpuInfo else { return }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(bitPattern: cpuInfo),
                vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            )
        }

        var current = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        for cpu in 0..<Int(cpuCount) {
            let offset = Int(CPU_STATE_MAX) * cpu
            current.user += UInt64(cpuInfo[offset + Int(CPU_STATE_USER)])
            current.system += UInt64(cpuInfo[offset + Int(CPU_STATE_SYSTEM)])
            current.idle += UInt64(cpuInfo[offset + Int(CPU_STATE_IDLE)])
            current.nice += UInt64(cpuInfo[offset + Int(CPU_STATE_NICE)])
        }
        defer { previousCPUTicks = current }
        guard let previousCPUTicks else { return }
        let usage = CPUTicks.usage(from: previousCPUTicks, to: current)
        cpuUser = usage.user
        cpuSystem = usage.system
        cpuIdle = usage.idle
        cpuUsage = min(1, usage.user + usage.system)
    }

    private func readMemory() {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let breakdown = MemoryBreakdown.calculate(
            total: memoryTotal,
            pageSize: UInt64(vm_kernel_page_size),
            counts: MemoryPageCounts(
                internalPages: UInt64(stats.internal_page_count),
                purgeablePages: UInt64(stats.purgeable_count),
                wiredPages: UInt64(stats.wire_count),
                compressedPages: UInt64(stats.compressor_page_count),
                inactivePages: UInt64(stats.inactive_count),
                freePages: UInt64(stats.free_count),
                speculativePages: UInt64(stats.speculative_count)
            )
        )
        memoryApp = breakdown.app
        memoryWired = breakdown.wired
        memoryCompressed = breakdown.compressed
        memoryCached = breakdown.cached
        memoryAvailable = breakdown.available
        memoryUsed = breakdown.used
        memoryUsage = memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0
    }

    private func readDiskCapacity() {
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey
        ]) else { return }
        diskTotal = Int64(values.volumeTotalCapacity ?? 0)
        let available = values.volumeAvailableCapacityForImportantUsage ?? 0
        diskUsed = max(0, diskTotal - available)
    }

    private func readDiskIO() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var totalRead: UInt64 = 0
        var totalWritten: UInt64 = 0
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard let value = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                  let statistics = value as? [String: Any] else { continue }
            totalRead += (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            totalWritten += (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        let now = Date()
        if let previousDiskIO {
            let elapsed = max(0.2, now.timeIntervalSince(previousDiskIO.date))
            let readDelta = totalRead >= previousDiskIO.read ? totalRead - previousDiskIO.read : 0
            let writeDelta = totalWritten >= previousDiskIO.written ? totalWritten - previousDiskIO.written : 0
            diskReadRate = Int64(Double(readDelta) / elapsed)
            diskWriteRate = Int64(Double(writeDelta) / elapsed)
        }
        previousDiskIO = (totalRead, totalWritten, now)
    }

    private func readNetwork() {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return }
        defer { freeifaddrs(pointer) }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var fallbackAddress: String?
        var preferredAddress: String?
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = item.pointee.ifa_addr else { continue }
            let flags = Int32(item.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: item.pointee.ifa_name)
            if address.pointee.sa_family == UInt8(AF_LINK), let data = item.pointee.ifa_data {
                let counters = data.assumingMemoryBound(to: if_data.self).pointee
                received += UInt64(counters.ifi_ibytes)
                sent += UInt64(counters.ifi_obytes)
            } else if address.pointee.sa_family == UInt8(AF_INET), let ip = Self.ipv4String(address) {
                fallbackAddress = fallbackAddress ?? ip
                if name == "en0" || name == "en1" { preferredAddress = ip }
            }
        }
        localIPAddress = preferredAddress ?? fallbackAddress ?? "—"
        let now = Date()
        if let previousNetwork {
            let elapsed = max(0.2, now.timeIntervalSince(previousNetwork.date))
            let receiveDelta = received >= previousNetwork.received ? received - previousNetwork.received : 0
            let sendDelta = sent >= previousNetwork.sent ? sent - previousNetwork.sent : 0
            downloadRate = Int64(Double(receiveDelta) / elapsed)
            uploadRate = Int64(Double(sendDelta) / elapsed)
        }
        previousNetwork = (received, sent, now)
    }

    private func readLoadAverage() {
        var values = [Double](repeating: 0, count: 3)
        if getloadavg(&values, 3) == 3 { loadAverages = values }
    }

    private func readBattery() -> BatterySnapshot {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [AnyObject]
        for source in list {
            guard let raw = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = raw[kIOPSCurrentCapacityKey] as? Double,
                  let maximum = raw[kIOPSMaxCapacityKey] as? Double else { continue }
            let state = raw[kIOPSPowerSourceStateKey] as? String
            let charging = raw[kIOPSIsChargingKey] as? Bool ?? false
            return BatterySnapshot(
                level: maximum > 0 ? current / maximum : 0,
                isCharging: charging || state == kIOPSACPowerValue,
                isPresent: true
            )
        }
        return BatterySnapshot()
    }

    nonisolated static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func readBluetoothDevices() -> [BluetoothDeviceSnapshot] {
        guard CBManager.authorization == .allowedAlways,
              let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return devices.compactMap { device in
            guard let address = device.addressString else { return nil }
            return BluetoothDeviceSnapshot(
                id: address,
                name: device.name ?? address,
                isConnected: device.isConnected()
            )
        }
        .sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func readGPUUsage() -> Double? {
        let gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard gpu != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(gpu) }
        guard let stats = IORegistryEntryCreateCFProperty(gpu, "PerformanceStatistics" as CFString,
                                                         kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
              let utilization = (stats["Device Utilization %"] as? NSNumber)?.doubleValue,
              (0...100).contains(utilization) else { return nil }
        return utilization / 100
    }

    private static func ipv4String(_ address: UnsafePointer<sockaddr>) -> String? {
        var socketAddress = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &socketAddress.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }
}
