import Foundation
import IOKit

struct TemperatureReadings: Equatable, Sendable {
    var cpu: Double?
    var gpu: Double?
    var battery: Double?

    enum Location: Sendable { case cpu, gpu, battery }

    // Report the hottest current sensor at each location, never a historical peak.
    mutating func include(_ celsius: Double, at location: Location) {
        guard celsius.isFinite, (1...125).contains(celsius) else { return }
        switch location {
        case .cpu: cpu = max(cpu ?? celsius, celsius)
        case .gpu: gpu = max(gpu ?? celsius, celsius)
        case .battery: battery = max(battery ?? celsius, celsius)
        }
    }
}

/// Read-only AppleSMC access. The driver layout and available keys vary by Mac.
/// Probe a bounded set of temperature keys, never enumerate the whole controller.
struct TemperatureSensors {
    enum Encoding: UInt32 {
        case float = 0x666c7420  // "flt "
        case fixed = 0x73703738  // "sp78"

        var size: UInt32 { self == .float ? 4 : 2 }

        func celsius(_ bits: UInt32) -> Double {
            switch self {
            case .float: Double(Float(bitPattern: UInt32(littleEndian: bits)))
            case .fixed: Double(Int16(bigEndian: Int16(truncatingIfNeeded: bits))) / 256
            }
        }
    }

    private struct Channel {
        let key: UInt32
        let location: TemperatureReadings.Location
        let encoding: Encoding
    }

    private static let candidates: [(TemperatureReadings.Location, [String])] = [
        (.cpu, ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X",
                "Tp0b", "Tp0f", "Tp0j", "Tp0n", "Tp0r", "Tp1h", "Tp1l", "Tp1p", "Tp1t",
                "Te05", "Te09", "Te0H", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
                "Tp0V", "Tp0Y", "Tp0e", "TC0P", "TC0D", "TC0E", "TC0F"]),
        (.gpu, ["Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "Tg0n", "Tg0r",
                "Tg0G", "Tg0H", "Tg0K", "Tg0d", "Tg0e", "Tg0k", "TG0D", "TG0P"]),
        (.battery, ["TB0T", "TB1T", "TB2T"])
    ]

    private var channels: [Channel] = []
    private var retryAfter: TimeInterval = 0
    private var cached = TemperatureReadings()
    private var sampledAt: TimeInterval?
    private var sampledExtras = false

    mutating func read(extras: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TemperatureReadings {
        if let sampledAt, now >= sampledAt, now - sampledAt < 3.5, !extras || sampledExtras {
            return extras ? cached : TemperatureReadings(cpu: cached.cpu)
        }
        guard now >= retryAfter else { return TemperatureReadings() }
        let result = sample(extras: extras)
        cached = result
        sampledAt = now
        sampledExtras = extras
        if result == TemperatureReadings() {
            channels.removeAll()
            retryAfter = now + 60
        }
        return result
    }

    private mutating func sample(extras: Bool) -> TemperatureReadings {
        var readings = TemperatureReadings()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return readings }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return readings }
        defer { IOServiceClose(connection) }

        if channels.isEmpty {
            for (location, names) in Self.candidates {
                for name in names {
                    let key = name.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                    if let encoding = Self.query(connection, key: key, read: .info, decode: { reply -> Encoding? in
                        guard let encoding = Encoding(rawValue: reply.loadUnaligned(fromByteOffset: 32, as: UInt32.self)),
                              reply.loadUnaligned(fromByteOffset: 28, as: UInt32.self) == encoding.size else { return nil }
                        return encoding
                    }) {
                        channels.append(Channel(key: key, location: location, encoding: encoding))
                    }
                }
            }
        }
        for sensor in channels where extras || sensor.location == .cpu {
            if let bits = Self.query(connection, key: sensor.key, read: .value(sensor.encoding), decode: {
                $0.loadUnaligned(fromByteOffset: 48, as: UInt32.self)
            }) {
                readings.include(sensor.encoding.celsius(bits), at: sensor.location)
            }
        }
        return readings
    }

    private enum Read { case info, value(Encoding) }

    // Use explicit offsets for the 80-byte SMC parameter block. Swift struct
    // padding is not an ABI contract. Reject malformed or failed replies.
    private static func query<T>(_ connection: io_connect_t, key: UInt32, read: Read,
                                 decode: (UnsafeRawBufferPointer) -> T?) -> T? {
        let size = 80
        return withUnsafeTemporaryAllocation(byteCount: size * 2, alignment: 8) { storage in
            guard let input = storage.baseAddress else { return nil }
            storage.initializeMemory(as: UInt8.self, repeating: 0)
            input.storeBytes(of: key, as: UInt32.self)
            switch read {
            case .info: storage[42] = 9
            case .value(let encoding):
                storage[42] = 5
                input.storeBytes(of: encoding.size, toByteOffset: 28, as: UInt32.self)
            }
            let output = input.advanced(by: size)
            var received = size
            guard IOConnectCallStructMethod(connection, 2, input, size, output, &received) == KERN_SUCCESS,
                  received == size, storage[size + 40] == 0 else { return nil }
            return decode(UnsafeRawBufferPointer(start: output, count: size))
        }
    }
}
