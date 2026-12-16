import Foundation

/// Bundled services run the same build as the client but never initialize
/// SwiftUI, global shortcuts, audio monitoring or the menu bar.
final class WorkerService: NSObject, NSXPCListenerDelegate, WorkerRPC {
    let role: WorkerRole
    private weak var peer: NSXPCConnection?
    private let lock = NSLock()
    private var tasks = [UUID: Task<Void, Never>]()

    init(role: WorkerRole) { self.role = role }

    static func main() -> Never {
        guard let role = WorkerRole.allCases.first(where: { $0.id == Bundle.main.bundleIdentifier }) else { exit(1) }
        let service = WorkerService(role: role)
        let listener = NSXPCListener.service()
        listener.delegate = service
        return withExtendedLifetime(service) {
            listener.resume()
            dispatchMain()
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let host = contents.appending(path: "MacOS/\(AppIdentity.name)", directoryHint: .notDirectory)
        var path = [CChar](repeating: 0, count: 4096)
        guard connection.effectiveUserIdentifier == getuid(),
              proc_pidpath(connection.processIdentifier, &path, UInt32(path.count)) > 0,
              String(cString: path) == host.resolvingSymlinksInPath().path else { return false }
        peer = connection
        connection.exportedInterface = NSXPCInterface(with: WorkerRPC.self)
        connection.remoteObjectInterface = NSXPCInterface(with: WorkerEvents.self)
        connection.exportedObject = self
        // Work runs on a separate queue. Closing the host end also stops a
        // service blocked in a filesystem call, without waiting on that queue.
        connection.invalidationHandler = { _exit(0) }
        connection.resume()
        return true
    }

    func cancel(_ ticket: UUID) {
        let task = lock.withLock { tasks[ticket] }
        task?.cancel()
    }

    func run(_ ticket: UUID, language: String, payload: Data, attachment: Data?, reply: @escaping (Data?, String?) -> Void) {
        guard let events = peer?.remoteObjectProxy as? WorkerEvents else { reply(nil, nil); return }
        events.progress(ticket, payload: Data())
        UserDefaults.standard.register(defaults: [L10n.preference: language])
        lock.lock()
        defer { lock.unlock() }
        tasks[ticket] = Task.detached(priority: .userInitiated) { [self] in
            defer { lock.withLock { tasks[ticket] = nil } }
            autoreleasepool {
                do {
                    try Task.checkCancellation()
                    let request = try JSONDecoder().decode(WorkerRequest.self, from: payload)
                    guard request.role == role else { reply(nil, CocoaError(.fileReadNoPermission).localizedDescription); return }
                    reply(try request.perform(attachment: attachment) { events.progress(ticket, payload: $0) }, nil)
                } catch {
                    // Only the localized message crosses the service boundary.
                    switch role {
                    case .disk, .applications, .junk: reply(nil, PermissionID.fileMessage(error))
                    default: reply(nil, error.localizedDescription)
                    }
                }
            }
        }
    }
}
