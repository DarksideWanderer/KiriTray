import CoreAudio
import Testing
@testable import TAIO

struct SoundRouteTests {
    private let headset = SoundDevice(id: 21, uid: "headset", name: "Headphones", roles: [.output, .alerts])
    private let mic = SoundDevice(id: 22, uid: "mic", name: "Headset mic", roles: [.input])
    private let speaker = SoundDevice(id: 23, uid: "speakers", name: "Speakers", roles: [.output, .alerts])

    @Test func workerNumbersCanBeStaleOrReferToAnotherDevice() {
        let inventory = AudioInventory(devices: [headset, mic, speaker], ids: [], processes: [])
        let local = inventory.resolvingDevices { ["headset": 23, "mic": 71, "speakers": 21][$0] }
        let routes = SoundRoutes(devices: local.devices, defaults: [.output: 23, .alerts: 23, .input: 71]) { _ in
            Issue.record("A matched default should not need another hardware lookup")
            return nil
        }
        #expect(!routes.incomplete)
        #expect(routes.devices.first { $0.id == 23 }?.name == "Headphones")
        #expect(routes.devices.first { $0.id == 71 }?.name == "Headset mic")
        #expect(SavedMix(outputUID: "speakers").output(in: routes.devices, fallback: 23) == 21)
    }

    @Test func defaultsCanArriveBeforeTheHeadsetAndItsMicrophone() {
        var lookups = [AudioDeviceID]()
        let routes = SoundRoutes(devices: [speaker], defaults: [.output: 21, .alerts: 21, .input: 22]) { id in
            lookups.append(id)
            return id == 21 ? ("headset", "Headphones") : ("mic", "Headset mic")
        }
        #expect(routes.incomplete)
        #expect(lookups.sorted() == [21, 22])
        #expect(routes.devices.count == 3)
        #expect(routes.devices.contains(headset))
        #expect(routes.devices.contains(mic))
        #expect(SavedMix().output(in: routes.devices, fallback: 21) == 21)
    }

    @Test func missingAlertRoleMergesIntoTheExistingDevice() {
        let partial = SoundDevice(id: 21, uid: "headset", name: "Headphones", roles: [.output])
        let routes = SoundRoutes(devices: [partial], defaults: [.output: 21, .alerts: 21]) { _ in ("headset", nil) }
        #expect(routes.devices == [headset])
        #expect(routes.incomplete)
    }

    @Test func unpluggedAndPrivateDevicesStayOutOfTheMenu() {
        let inventory = AudioInventory(devices: [headset, mic, speaker, speaker], ids: [], processes: [])
        let local = inventory.resolvingDevices { ["headset": 0, "speakers": 23][$0] }
        #expect(local.devices == [speaker])
        let routes = SoundRoutes(devices: local.devices, defaults: [.output: 23, .alerts: 45, .input: 22]) {
            $0 == 45 ? ("com.darkside.TAIO.mix.test", "Internal mixer") : nil
        }
        #expect(routes.devices == [speaker])
        #expect(routes.incomplete)
        #expect(SavedMix(outputUID: "headset").output(in: routes.devices, fallback: 23) == 23)
    }
}
