import Foundation
import Combine
import Darwin

enum WorkerRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case junk, disk, applications, windows, menu, audio, ocr

    var id: String { "com.darkside.TAIO." + rawValue }
    var title: String {
        switch self {
        case .junk: AppSection.junk.title
        case .disk: AppSection.disk.title
        case .applications: AppSection.applications.title
        case .windows: L10n.tr("worker.windows")
        case .menu: L10n.tr("worker.menu")
        case .audio: L10n.tr("worker.audio")
        case .ocr: L10n.tr("worker.ocr")
        }
    }

    func owns(_ pid: pid_t) -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        var path = [CChar](repeating: 0, count: 4096)
        let executable = bundle.appending(path: "Contents/MacOS/" + rawValue, directoryHint: .notDirectory)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path) == executable.path
    }

    var bundle: URL {
        Bundle.main.bundleURL.appending(path: "Contents/XPCServices/\(id).xpc", directoryHint: .isDirectory)
    }
}

@objc protocol WorkerRPC {
    func cancel(_ ticket: UUID)
    func run(_ ticket: UUID, language: String, payload: Data, attachment: Data?, reply: @escaping (Data?, String?) -> Void)
}

@objc protocol WorkerEvents {
    func progress(_ ticket: UUID, payload: Data)
}

struct WorkerFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static var disconnected: Self { Self(message: L10n.tr("worker.disconnected")) }
    static var timeout: Self { Self(message: L10n.tr("worker.timeout")) }
    static var stopped: Self { Self(message: L10n.tr("worker.stopped")) }
}

private final class WorkerReceiver: NSObject, WorkerEvents {
    let deliver: (UUID, Data) -> Void
    init(deliver: @escaping (UUID, Data) -> Void) { self.deliver = deliver }
    func progress(_ ticket: UUID, payload: Data) { deliver(ticket, payload) }
}

/// One channel per failure domain. A failed or retired channel is never
/// reused. A late reply cannot complete a request on the next connection.
@MainActor
final class WorkerSupervisor: ObservableObject {
    static let shared = WorkerSupervisor()

    struct Status {
        var pid: pid_t?
        var active = 0
        var issue: String?
        var hosted = false
        var paused = false
    }

    private final class Channel {
        struct Call {
            let continuation: CheckedContinuation<Data, Error>
            let progress: @Sendable (Data) -> Void
            let limit: Duration
            var deadline: ContinuousClock.Instant
        }
        let connection: NSXPCConnection
        var calls: [UUID: Call] = [:]
        var idle: Task<Void, Never>?
        var deadline: Task<Void, Never>?

        init(_ role: WorkerRole) { connection = NSXPCConnection(serviceName: role.id) }
        deinit { idle?.cancel(); deadline?.cancel(); connection.invalidate() }
    }

    @Published private(set) var status: [WorkerRole: Status] = [:]
    private var channels: [WorkerRole: Channel] = [:]

    private func channel(_ role: WorkerRole) -> Channel {
        if let channel = channels[role] { return channel }
        let channel = Channel(role)
        channels[role] = channel
        let connection = channel.connection
        connection.remoteObjectInterface = NSXPCInterface(with: WorkerRPC.self)
        connection.exportedInterface = NSXPCInterface(with: WorkerEvents.self)
        connection.exportedObject = WorkerReceiver { [weak self, weak channel] ticket, data in
            Task { @MainActor in
                guard let self, let channel, self.channels[role] === channel,
                      let call = channel.calls[ticket] else { return }
                channel.calls[ticket]?.deadline = .now + call.limit
                self.publish(role, channel)
                call.progress(data)
            }
        }
        let disconnected: @Sendable () -> Void = { [weak self, weak channel] in
            Task { @MainActor in
                guard let self, let channel, self.channels[role] === channel else { return }
                self.retire(role, error: .disconnected)
            }
        }
        connection.interruptionHandler = disconnected
        connection.invalidationHandler = disconnected
        connection.resume()
        return channel
    }

    private func publish(_ role: WorkerRole, _ channel: Channel) {
        let pid = channel.connection.processIdentifier
        if status[role]?.active != channel.calls.count || status[role]?.pid != (pid > 0 ? pid : nil) {
            status[role] = Status(pid: pid > 0 ? pid : nil, active: channel.calls.count)
        }
    }

    func useHost(_ role: WorkerRole) {
        retire(role, error: nil)
        status[role] = Status(issue: L10n.tr("worker.local"), hosted: true)
    }

    func stop(_ role: WorkerRole) {
        retire(role, error: .stopped, force: true)
        status[role] = Status(issue: WorkerFailure.stopped.message, paused: true)
    }

    func restart(_ role: WorkerRole) async {
        let previous = status[role]?.pid
        stop(role)
        if let previous {
            for _ in 0..<30 where role.owns(previous) {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
        // Never replay the user's previous request.
        status[role] = Status()
        do {
            let _: pid_t = try await WorkerRequest.ping(role).call(limit: .seconds(20))
        } catch {
            if channels[role] == nil { status[role] = Status(issue: error.localizedDescription) }
        }
    }

    func shutdown() {
        for role in Array(channels.keys) { retire(role, error: .stopped) }
    }

    private func retire(_ role: WorkerRole, error: WorkerFailure?, force: Bool = false) {
        guard let channel = channels.removeValue(forKey: role) else { return }
        channel.deadline?.cancel()
        channel.idle?.cancel()
        // A suspended service cannot process its invalidation handler. Limit
        // forced termination to this connection's verified, read-only worker.
        let pid = channel.connection.processIdentifier
        if force && role.owns(pid) {
            kill(pid, SIGKILL)
        }
        channel.connection.invalidate()
        status[role] = Status(issue: error?.message)
        for call in channel.calls.values {
            call.continuation.resume(throwing: error ?? WorkerFailure.disconnected)
        }
        channel.calls.removeAll()
    }

    private func finish(_ role: WorkerRole, ticket: UUID, result: Result<Data, Error>) {
        guard let channel = channels[role], let call = channel.calls.removeValue(forKey: ticket) else { return }
        call.continuation.resume(with: result)
        publish(role, channel)
        if case .failure(let error) = result, error is CancellationError {
            // Cancelling one selection must not tear down another live query.
            (channel.connection.remoteObjectProxy as? WorkerRPC)?.cancel(ticket)
        }
        if channel.calls.isEmpty {
            channel.deadline?.cancel()
            channel.deadline = nil
            channel.idle = Task { [weak self, weak channel] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, let channel, self.channels[role] === channel, channel.calls.isEmpty else { return }
                self.retire(role, error: nil)
            }
        }
    }

    private func scheduleDeadline(_ role: WorkerRole, _ channel: Channel) {
        channel.deadline?.cancel()
        guard let deadline = channel.calls.values.map(\.deadline).min() else { return }
        channel.deadline = Task { [weak self, weak channel] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, let channel, self.channels[role] === channel else { return }
            if channel.calls.values.contains(where: { $0.deadline <= .now }) {
                self.retire(role, error: .timeout, force: true)
            } else { self.scheduleDeadline(role, channel) }
        }
    }

    func request(_ role: WorkerRole, data: Data, attachment: Data?, limit: Duration,
                 progress: @escaping @Sendable (Data) -> Void) async throws -> Data {
        try Task.checkCancellation()
        guard status[role]?.paused != true else { throw WorkerFailure.stopped }
        let ticket = UUID()
        let result: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let channel = channel(role)
                channel.idle?.cancel()
                channel.calls[ticket] = Channel.Call(continuation: continuation, progress: progress,
                                                     limit: limit, deadline: .now + limit)
                publish(role, channel)
                scheduleDeadline(role, channel)
                let proxy = channel.connection.remoteObjectProxyWithErrorHandler { [weak self, weak channel] _ in
                    Task { @MainActor in
                        guard let self, let channel, self.channels[role] === channel else { return }
                        self.retire(role, error: .disconnected)
                    }
                } as? WorkerRPC
                guard let proxy else { retire(role, error: .disconnected); return }
                proxy.run(ticket, language: L10n.current.language, payload: data, attachment: attachment) { [weak self] response, issue in
                    Task { @MainActor in
                        let value: Result<Data, Error> = response.map { .success($0) }
                            ?? .failure(WorkerFailure(message: issue ?? WorkerFailure.disconnected.message))
                        self?.finish(role, ticket: ticket, result: value)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(role, ticket: ticket, result: .failure(CancellationError())) }
        }
        try Task.checkCancellation()
        return result
    }
}
