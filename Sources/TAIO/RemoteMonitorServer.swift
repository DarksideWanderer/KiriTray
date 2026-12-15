import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import SwiftUI

struct RemoteMonitorPayload: Codable {
    let cpu: Double
    let memory: Double
    let download: Int64
    let upload: Int64
    let uptime: TimeInterval
    let batteryLevel: Double
    let batteryCharging: Bool
    let updatedAt: Date
}

@MainActor
final class RemoteMonitorServer: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var port: UInt16?
    @Published private(set) var urlString = ""
    @Published var errorMessage: String?

    private var listener: NWListener?
    private var provider: (() -> RemoteMonitorPayload)?
    private var connections: [NWConnection] = []
    private let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    func start(host: String, provider: @escaping () -> RemoteMonitorPayload) {
        guard !isRunning else { return }
        guard host != "—", !host.isEmpty else {
            errorMessage = L10n.tr("no.local.ip.address.detected")
            return
        }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: .any)
            self.provider = provider
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener else { return }
                    switch state {
                    case .ready:
                        let port = listener.port?.rawValue ?? 0
                        self.port = port
                        self.urlString = "http://\(host):\(port)/monitor?token=\(self.token)"
                        self.isRunning = true
                    case .failed(let error), .waiting(let error):
                        self.errorMessage = error.localizedDescription
                        self.stop()
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        isRunning = false
        port = nil
        urlString = ""
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.remove(connection) } }
        }
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.respond(on: connection, requestData: buffer)
                } else if isComplete || error != nil {
                    self.remove(connection)
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(on connection: NWConnection, requestData: Data) {
        let request = String(data: requestData, encoding: .utf8) ?? ""
        let firstLine = request.components(separatedBy: "\r\n").first ?? ""
        let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        guard path.contains("token=\(token)"),
              let provider,
              let payload = try? JSONEncoder().encode(provider()) else {
            send(status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Forbidden".utf8), on: connection)
            return
        }

        if path.hasPrefix("/api/status") {
            send(status: "200 OK", contentType: "application/json; charset=utf-8", body: payload, on: connection)
        } else if path.hasPrefix("/monitor") {
            let body = Data(Self.html(token: token).utf8)
            send(status: "200 OK", contentType: "text/html; charset=utf-8", body: body, on: connection)
        } else {
            send(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), on: connection)
        }
    }

    private func send(status: String, contentType: String, body: Data, on connection: NWConnection) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.remove(connection) }
        })
    }

    private func remove(_ connection: NWConnection) {
        connection.cancel()
        connections.removeAll { $0 === connection }
    }

    private static func html(token: String) -> String {
        """
        <!doctype html><html lang="\(L10n.current.language)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>\(L10n.tr("taio.system.monitor"))</title>
        <style>
        :root{color-scheme:light dark;font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#f2f2f7;color:#1c1c1e}
        @media(prefers-color-scheme:dark){:root{background:#000;color:#fff}.card{background:#1c1c1e!important}}
        body{margin:0;padding:24px}.title{font-size:28px;font-weight:700;margin-bottom:18px}.grid{display:grid;grid-template-columns:1fr 1fr;gap:12px}
        .card{background:#fff;border-radius:18px;padding:18px;box-shadow:0 1px 6px #00000012}.label{font-size:13px;opacity:.55}.value{font-size:22px;font-weight:650;margin-top:5px}
        .wide{grid-column:1/-1}.footer{font-size:12px;opacity:.45;margin-top:18px;text-align:center}
        </style></head><body><div class="title">\(L10n.tr("taio.system.monitor"))</div><div class="grid">
        <div class="card"><div class="label">CPU</div><div class="value" id="cpu">—</div></div>
        <div class="card"><div class="label">\(L10n.tr("memory"))</div><div class="value" id="memory">—</div></div>
        <div class="card"><div class="label">\(L10n.tr("download"))</div><div class="value" id="download">—</div></div>
        <div class="card"><div class="label">\(L10n.tr("upload"))</div><div class="value" id="upload">—</div></div>
        <div class="card wide"><div class="label">\(L10n.tr("battery"))</div><div class="value" id="battery">—</div></div>
        </div><div class="footer" id="updated">\(L10n.tr("waiting.for.data"))</div>
        <script>
        const token='\(token)';
        function bytes(v){const u=['B/s','KB/s','MB/s','GB/s'];let i=0,n=v;while(n>=1024&&i<u.length-1){n/=1024;i++}return n.toLocaleString(document.documentElement.lang,{minimumFractionDigits:1,maximumFractionDigits:1})+' '+u[i]}
        async function refresh(){try{const r=await fetch('/api/status?token='+token,{cache:'no-store'});const d=await r.json();
        cpu.textContent=Math.round(d.cpu*100)+'%';memory.textContent=Math.round(d.memory*100)+'%';download.textContent=bytes(d.download);upload.textContent=bytes(d.upload);
        battery.textContent=d.batteryLevel?Math.round(d.batteryLevel*100)+'% · '+(d.batteryCharging?'\(L10n.tr("charging"))':'\(L10n.tr("on.battery"))'):'\(L10n.tr("unavailable.remotemonitorserver"))';updated.textContent='\(L10n.tr("updated")) '+new Date(d.updatedAt).toLocaleTimeString(document.documentElement.lang);}catch(e){updated.textContent='\(L10n.tr("disconnected"))'}}
        refresh();setInterval(refresh,2000);
        </script></body></html>
        """
    }
}

struct RemoteMonitorAccessView: View {
    @ObservedObject var server: RemoteMonitorServer
    let monitor: SystemMonitorService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Text(L10n.tr("view.on.phone")).font(.title2.bold())
            Text(L10n.tr("open.this.url.on.a.phone.on.the"))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            HStack {
                Text(L10n.tr("for.mobile.monitoring.and.device.communication.off.by"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("local.network")) { PermissionCenter.showSettings(for: .localNetwork) }
            }.font(.callout)

            if let qr = qrImage(server.urlString) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 240, height: 240)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
            } else {
                ToolEmptyState(title: L10n.tr("not.started"), symbol: "qrcode")
                    .frame(height: 240)
            }

            if !server.urlString.isEmpty {
                Text(server.urlString)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(3)
                Button(L10n.tr("copy.address")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(server.urlString, forType: .string)
                }
            }

            HStack {
                Button(L10n.tr("close")) { dismiss() }
                if server.isRunning {
                    Button(L10n.tr("stop.service"), role: .destructive) { server.stop() }
                } else {
                    Button(L10n.tr("start.service")) {
                        server.start(host: monitor.snapshot.localIPAddress) {
                            RemoteMonitorPayload(
                                cpu: monitor.snapshot.cpuUsage,
                                memory: monitor.snapshot.memoryUsage,
                                download: monitor.snapshot.downloadRate,
                                upload: monitor.snapshot.uploadRate,
                                uptime: monitor.systemUptime,
                                batteryLevel: monitor.snapshot.battery.isPresent ? monitor.snapshot.battery.level : 0,
                                batteryCharging: monitor.snapshot.battery.isCharging,
                                updatedAt: Date()
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .alert(L10n.tr("remote.monitor"), isPresented: Binding(get: { server.errorMessage != nil }, set: { if !$0 { server.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { server.errorMessage = nil }
        } message: { Text(server.errorMessage ?? "") }
    }

    private func qrImage(_ value: String) -> NSImage? {
        guard !value.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: .zero)
    }
}
