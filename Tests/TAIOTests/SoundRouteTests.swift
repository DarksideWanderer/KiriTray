import CoreAudio
import Foundation
import Testing
@testable import TAIO

struct SoundRouteTests {
    private let headset = SoundDevice(id: 21, uid: "headset", name: "Headphones", roles: [.output, .alerts])
    private let mic = SoundDevice(id: 22, uid: "mic", name: "Headset mic", roles: [.input])
    private let speaker = SoundDevice(id: 23, uid: "speakers", name: "Speakers", roles: [.output, .alerts])

    @Test func workerProcessNumbersAreReboundBeforeMutingOrMixing() {
        let editor = SoundProcess(id: 147, pid: 784, name: "Code", running: true, bundleID: "com.microsoft.VSCode")
        let player = SoundProcess(id: 145, pid: 532, name: "Music", running: false, bundleID: "example.music")
        let remote = SoundProcess(id: 134, pid: 3359, name: "Remote", running: false, bundleID: "example.remote")
        let worker = AudioInventory(devices: [speaker], ids: [134, 145, 147], processes: [editor, player, remote])
        let owners: [AudioObjectID: pid_t] = [145: 784, 147: 532, 156: 3359, 199: 100]
        let local = worker.resolvingProcesses(localIDs: Set(owners.keys), host: 100, pid: { owners[$0] },
                                              running: { $0 != 145 })
        #expect(local.devices == [speaker])
        #expect(local.ids == [145, 147, 156, 199])
        #expect(local.processes.map(\.id) == [145, 147, 156])
        #expect(local.processes.map(\.pid) == [784, 532, 3359])
        #expect(local.processes.map(\.name) == ["Code", "Music", "Remote"])
        #expect(local.processes.map(\.running) == [false, true, true])
        #expect(local.processes.first?.bundleID == editor.bundleID)
    }

    @Test func staleWorkerProcessesCannotTargetAnUnrelatedAppOrTheHost() {
        let old = SoundProcess(id: 11, pid: 71, name: "Gone", running: true, bundleID: "example.gone")
        let host = SoundProcess(id: 12, pid: 72, name: "Host", running: true)
        let helper = SoundProcess(id: 13, pid: 73, name: "Helper", running: true, isApplication: false)
        let worker = AudioInventory(devices: [], ids: [11, 12, 13], processes: [old, host, helper])
        let owners: [AudioObjectID: pid_t] = [0: 71, 11: 999, 12: 72, 14: 73, 15: 73]
        let local = worker.resolvingProcesses(localIDs: [0, 11, 12, 13, 14, 15], host: 72,
                                              pid: { owners[$0] }, running: { $0 == 14 ? nil : true })
        #expect(local.ids == [11, 12, 13, 14, 15])
        #expect(local.processes == [SoundProcess(id: 15, pid: 73, name: "Helper", running: true, isApplication: false)])
    }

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
