import Foundation
import Testing
@testable import TAIO

struct ModuleLifecycleTests {
    @Test func navigationListsEveryToolExactlyOnce() {
        let destinations = ToolGroup.allCases.flatMap(\.sections)
        #expect(destinations.count == Set(destinations).count)
        #expect(Set(destinations) == Set(AppSection.allCases).subtracting([.overview]))
        #expect(ToolGroup.windows.sections == [.windows, .iTab, .menuBar])
        #expect(AppSection.iTab.title == L10n.tr("itab.switcher"))
    }

    @Test func statusItemRequestsOnlyDisplayedMetrics() {
        #expect(MetricDemand.label(.iconOnly).interval == nil)
        #expect(MetricDemand.label(.cpu) == .cpu)
        #expect(MetricDemand.label(.memory) == .memory)
        #expect(MetricDemand.label(.combined) == [.cpu, .memory])
        #expect(MetricDemand.label(.network) == .network)
        #expect(MetricDemand.label(.battery) == .battery)
        #expect(MetricDemand.label(.disk) == .capacity)
        #expect(MetricDemand.capacity.interval == 15)
        #expect(MetricDemand.battery.interval == 15)
        #expect(MetricDemand.dashboard.interval == 2)
        #expect(!MetricDemand.dashboard.contains(.details))
    }

    @Test @MainActor func metricsFollowOverlappingConsumersAndReturnToIdle() {
        let monitor = SystemMonitorService()
        #expect(monitor.demand.isEmpty)
        monitor.setMenuMode(.battery)
        monitor.setDashboardVisible(true)
        #expect(monitor.demand == [.battery, .dashboard])
        monitor.setDetailsVisible(true)
        monitor.setMenuMode(.iconOnly)
        #expect(monitor.demand == .full)
        monitor.setDetailsVisible(false)
        #expect(monitor.demand == .dashboard)
        monitor.setDashboardVisible(false)
        #expect(monitor.demand.isEmpty)
    }

    @Test @MainActor func automationAndVisiblePageShareOneSamplingLifetime() throws {
        let suite = "TAIO.AppOffTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = AppOffStore(defaults: preferences)
        #expect(!store.isSampling)
        #expect(store.memoryHistory.isEmpty)
        store.setViewVisible(true)
        #expect(store.isSampling)
        #expect(store.memoryHistory.count == 1)
        store.setViewVisible(false)
        #expect(!store.isSampling)
        #expect(store.applications.isEmpty)

        // Isolated preferences have no exit rules or total memory limit.
        store.setAutomationEnabled(true)
        #expect(AppOffStore.automationRequested(in: preferences))
        #expect(store.isSampling)
        store.setViewVisible(true)
        store.setViewVisible(false)
        #expect(store.isSampling)
        let restored = AppOffStore(defaults: preferences)
        #expect(restored.isSampling)
        restored.setAutomationEnabled(false)
        #expect(!restored.isSampling)
        store.setAutomationEnabled(false)
        #expect(!store.isSampling)
        #expect(!AppOffStore.automationRequested(in: preferences))
    }
}
