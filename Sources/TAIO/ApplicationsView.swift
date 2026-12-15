import SwiftUI

struct ApplicationsView: View {
    @EnvironmentObject private var store: ApplicationsStore
    @State private var selectedApplication: InstalledApplication?
    @State private var search = ""
    @State private var confirmUninstall = false
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var operationError: Error?

    private var filtered: [InstalledApplication] {
        search.isEmpty ? store.applications : store.applications.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.bundleIdentifier.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let folder = store.extraDirectory {
                HStack {
                    Label(folder.path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L10n.tr("scan.default.folders.only")) { store.includeDirectory(nil) }.disabled(store.isLoading)
                }.padding(12)
                Divider()
            }
            if let error = store.discoveryError {
                ToolEmptyState(title: L10n.tr("cannot.read.applications.folder"), symbol: "exclamationmark.triangle", message: error) {
                    Button(L10n.tr("retry")) { store.refresh() }
                    Button(L10n.tr("choose.folder")) { store.chooseDirectory() }
                }
            } else if store.applications.isEmpty && store.isRefreshing {
                ProgressView(L10n.tr("finding.apps")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.applications.isEmpty {
                ToolEmptyState(title: L10n.tr("no.apps.found"), symbol: "app.badge",
                               message: L10n.tr("include.an.external.drive.or.another.installation.folder")) {
                    Button(L10n.tr("refresh")) { store.refresh() }
                    Button(L10n.tr("choose.folder")) { store.chooseDirectory() }.buttonStyle(.borderedProminent)
                }
            } else if filtered.isEmpty {
                ToolEmptyState(title: L10n.tr("no.matching.apps"), symbol: "magnifyingglass",
                               message: L10n.tr("search.by.app.name.or.identifier")) {
                    Button(L10n.tr("clear.search")) { search = "" }
                }
            } else {
                applicationList
            }
        }
        .onChange(of: store.applications) { _, apps in
            if let selectedApplication, !apps.contains(where: { $0.id == selectedApplication.id }) {
                self.selectedApplication = nil
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(L10n.tr("app.manager"))
        .searchable(text: $search, prompt: L10n.tr("search.apps"))
        .toolbar {
            Button(L10n.tr("add.scan.folder"), systemImage: "folder.badge.plus") { store.chooseDirectory() }
                .disabled(store.isLoading)
            Button { store.refresh() } label: { Label(L10n.tr("refresh"), systemImage: "arrow.clockwise") }
                .disabled(store.isRefreshing || store.isMoving)
        }
        .onChange(of: selectedApplication) { _, app in
            if let app { store.analyze(app) } else { store.clearAnalysis() }
        }
        .confirmationDialog(L10n.tr("uninstall", "\(selectedApplication?.name ?? "")"), isPresented: $confirmUninstall) {
            Button(L10n.tr("move.selection.to.trash"), role: .destructive) {
                guard let app = selectedApplication else { return }
                store.uninstall(app) { error in
                    operationError = error
                    if !store.applications.contains(where: { $0.id == app.id }), selectedApplication?.id == app.id { selectedApplication = nil }
                }
            }
        } message: {
            Text(L10n.tr("move.to.the.trash.you.can.restore.them", "\(store.selectedIDs.count)"))
        }
        .alert((operationError as? AppRemovalFailure)?.title ?? L10n.tr("uninstall.failed"), isPresented: Binding(
            get: { operationError != nil }, set: { if !$0 { operationError = nil } }
        ), presenting: operationError) { error in
            if let failure = error as? AppRemovalFailure {
                if let permission = failure.permission {
                    Button(L10n.tr("permission.open.section", PermissionCenter.descriptor(for: permission).title)) {
                        permissions.openSettings(for: permission)
                    }
                }
                if failure.permission != nil || failure.appMoved {
                    Button(L10n.tr("show.in.finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([failure.target])
                    }
                }
            }
            Button(L10n.tr("close"), role: .cancel) {}
        } message: { error in Text(error.localizedDescription) }
    }

    private var applicationList: some View {
        HSplitView {
            List(filtered, selection: $selectedApplication) { app in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 38, height: 38)
                    VStack(alignment: .leading) {
                        Text(app.name)
                        if store.hasOtherInstall(app) {
                            Text(app.url.path).font(.caption2).lineLimit(1).truncationMode(.middle).help(app.url.path)
                        }
                        Text("\(app.version) · \(app.bundleIdentifier)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .tag(app)
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .disabled(store.isMoving)
            .frame(minWidth: 280, idealWidth: 330, maxHeight: .infinity)

            Group {
                if let app = selectedApplication {
                    ApplicationDetail(application: app, confirmUninstall: $confirmUninstall)
                } else {
                    ToolEmptyState(title: L10n.tr("select.an.app"), symbol: "app.badge")
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }

    }
}

private struct ApplicationDetail: View {
    @EnvironmentObject private var store: ApplicationsStore
    let application: InstalledApplication
    @Binding var confirmUninstall: Bool

    private var selectedSize: Int64 {
        store.relatedFiles.filter { store.selectedIDs.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: application.url.path)).resizable().frame(width: 58, height: 58)
                VStack(alignment: .leading) {
                    Text(application.name).font(.title2.bold())
                    Text(application.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if store.isAnalyzing { ProgressView() }
            }
            .padding(18)
            Divider()
            if !store.skippedLocations.isEmpty {
                Label(L10n.tr("unchecked.folders") + " · " + store.skippedLocations.formatted(.list(type: .and).locale(L10n.current.locale)), systemImage: "exclamationmark.triangle")
                    .font(.callout).textSelection(.enabled).padding(10)
            }
            if let error = store.errorMessage {
                ToolEmptyState(title: L10n.tr("analysis.failed"), symbol: "exclamationmark.triangle", message: error)
            } else if store.relatedFiles.isEmpty, !store.isAnalyzing {
                ToolEmptyState(title: L10n.tr("no.related.files.found"), symbol: "doc.text.magnifyingglass")
            } else {
                List {
                    ForEach(RelatedFileCategory.allCases, id: \.self) { category in
                        let files = store.relatedFiles.filter { $0.category == category }
                        if !files.isEmpty {
                            Section(category.title) {
                                ForEach(files) { file in
                                    Toggle(isOn: Binding(
                                        get: { store.selectedIDs.contains(file.id) },
                                        set: { value in if value { store.selectedIDs.insert(file.id) } else { store.selectedIDs.remove(file.id) } }
                                    )) {
                                        HStack {
                                            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 24, height: 24)
                                            VStack(alignment: .leading) {
                                                Text(file.url.lastPathComponent)
                                                Text(file.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer()
                                            Text(file.reason(for: application, multipleInstalls: store.hasOtherInstall(application)))
                                                .font(.caption).foregroundStyle(file.confidence < 90 ? Color.orange : Color.secondary)
                                                .lineLimit(1)
                                            Text(TAIOFormat.bytes(file.size)).foregroundStyle(.secondary).monospacedDigit()
                                        }
                                    }
                                    .disabled(file.snapshot == nil || store.isMoving)
                                    .help(file.url.path)
                                    .contextMenu {
                                        Button(L10n.tr("show.in.finder")) {
                                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(L10n.tr("selected", "\(store.selectedIDs.count)", TAIOFormat.bytes(selectedSize)))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("show.in.finder")) { NSWorkspace.shared.activateFileViewerSelecting([application.url]) }
                Button(L10n.tr("analyze.again")) { store.analyze(application) }.disabled(store.isLoading)
                Button(L10n.tr("move.to.trash"), role: .destructive) { confirmUninstall = true }
                    .disabled(store.selectedIDs.isEmpty || store.isLoading || store.analyzedApplicationID != application.id)
            }
            .padding(12)
        }
    }
}
