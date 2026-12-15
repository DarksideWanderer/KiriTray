import SwiftUI

@MainActor
final class JunkStore: ObservableObject {
    @Published private(set) var index: JunkIndex?
    @Published private(set) var scanning = false
    @Published private(set) var moving = false
    @Published private(set) var progress: JunkScanner.Progress?
    @Published private(set) var processed = 0
    @Published private(set) var planned = 0
    @Published var notice: String?
    @Published var folder: URL?
    @Published var days = 0
    @Published var minimumMiB = 0
    @Published var containers = false
    @Published var kinds = Set(JunkKind.allCases).subtracting([.installer, .trash])
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func clear() {
        index = nil
        notice = nil
    }

    func scan(keepingNotice: Bool = false) {
        guard !scanning, !moving else { return }
        index = nil
        if !keepingNotice { notice = nil }
        scanning = true
        let token = UUID()
        generation = token
        let cutoff = days == 0 ? Date.distantFuture : Date().addingTimeInterval(-86_400 * Double(days))
        let minimum = Int64(minimumMiB) * 1_048_576
        let selected = folder
        let types = selected == nil ? kinds : [.log, .temporary]
        let locations = JunkLocations(containers: containers, downloads: kinds.contains(.installer),
                                      trash: kinds.contains(.trash), developer: kinds.contains(.developer),
                                      system: kinds.contains(.system))
        let update: @Sendable (JunkScanner.Progress) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == token, self.scanning else { return }
                self.progress = value
            }
        }
        task = Task {
            defer { scanning = false; task = nil; progress = nil }
            do {
                index = try await BackgroundWork.run {
                    let plan = try selected.map { JunkLocations.Plan(roots: [.init(url: $0, kind: nil)]) }
                        ?? locations.discover()
                    return try JunkIndex.build(plan: plan, cutoff: cutoff, minimumBytes: minimum,
                                               kinds: types, progress: update)
                }
            } catch is CancellationError { }
            catch { notice = error.localizedDescription }
        }
    }

    func stop() { task?.cancel() }

    func trash(_ selection: JunkIndex.Selection, count: Int) {
        guard let index, !moving, !scanning, count > 0 else { return }
        moving = true
        planned = count
        processed = 0
        let token = UUID()
        generation = token
        let worker = Task.detached(priority: .userInitiated) { [weak self] in
            try index.remove(selection, progress: { [weak self] n in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.processed = n
                }
            })
        }
        task = Task {
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                notice = L10n.tr("trashed.skipped", String(result.moved), String(result.skipped))
                if result.stopped { notice = L10n.tr("junk.stopped") + " · " + (notice ?? "") }
            } catch { notice = error.localizedDescription }
            moving = false
            task = nil
            self.index = nil
            if !Task.isCancelled { scan(keepingNotice: true) }
        }
    }
}
