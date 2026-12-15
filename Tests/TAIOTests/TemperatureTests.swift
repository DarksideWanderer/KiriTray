import AppKit
import Testing
@testable import TAIO

struct TemperatureTests {
    @Test func decodesSensorFormats() {
        #expect(TemperatureSensors.Encoding.float.celsius(Float(44.25).bitPattern) == 44.25)
        #expect(TemperatureSensors.Encoding.fixed.celsius(0x802A) == 42.5)
        #expect(TemperatureSensors.Encoding.fixed.celsius(0x80FF) == -0.5)
        #expect(TemperatureSensors.Encoding(rawValue: 0) == nil)
    }

    @Test func temperaturesOnlyUseValidSamplesFromTheirOwnComponent() {
        var t = TemperatureReadings()
        for invalid: Double in [.nan, .infinity, -.infinity, 0, -45, 128, 255] {
            t.include(invalid, at: .cpu)
            #expect(TAIOFormat.temperature(invalid) == "—")
        }
        #expect(t == TemperatureReadings())
        t.include(39.5, at: .cpu)
        t.include(42.75, at: .cpu)
        t.include(41.0, at: .cpu)
        t.include(47.0, at: .gpu)
        t.include(26.5, at: .battery)
        #expect(t == TemperatureReadings(cpu: 42.75, gpu: 47, battery: 26.5))
        #expect(TAIOFormat.temperature(t.cpu) == "43°C")
        #expect(TAIOFormat.temperature(nil) == "—")
    }

    @Test func temperatureDemandFollowsVisibleConsumers() {
        for mode in TAIMenuBarDisplayMode.allCases {
            #expect(MetricDemand.label(mode).contains(.temperature) == [.cpu, .temperature, .combined].contains(mode))
            #expect(!MetricDemand.label(mode).contains(.details))
        }
        #expect(MetricDemand.dashboard.contains(.temperature))
        #expect(MetricDemand.full.contains(.temperature))
    }

    @Test @MainActor func menuMetersKeepFixedWidthAndExposeTemperatures() {
        var sample = SystemMetricsSnapshot()
        let initial = StatusMeter.image(mode: .cpu, snapshot: sample)
        #expect(initial.isTemplate)
        sample.cpuUsage = 1
        sample.temperatures.cpu = 101.25
        let updated = StatusMeter.image(mode: .cpu, snapshot: sample)
        #expect(updated.size == initial.size)
        #expect(updated.accessibilityDescription?.contains("101°C") == true)
        #expect(StatusMeter.description(mode: .temperature, snapshot: sample) == "CPU 101°C")
        #expect(StatusMeter.description(mode: .combined, snapshot: sample).contains("101°C"))
    }
}
