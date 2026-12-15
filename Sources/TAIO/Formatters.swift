import Foundation

enum TAIOFormat {
    static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb, .gb, .tb],
                                   spellsOutZero: false).locale(L10n.current.locale))
    }

    static func temperature(_ degrees: Double?) -> String {
        guard let degrees, degrees.isFinite, (1...125).contains(degrees) else { return "—" }
        return "\(Int(degrees.rounded()))°C"
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)).locale(L10n.current.locale))
    }

    static func speed(_ bytesPerSecond: Int64) -> String {
        "\(bytes(bytesPerSecond))/s"
    }

    static func uptime(_ interval: TimeInterval) -> String {
        let totalMinutes = max(0, Int(interval) / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes / 60) % 24
        let minutes = totalMinutes % 60
        if days > 0 { return L10n.tr("uptime.days.hours.minutes", "\(days)", "\(hours)", "\(minutes)") }
        if hours > 0 { return L10n.tr("uptime.hours.minutes", "\(hours)", "\(minutes)") }
        return L10n.tr("duration.minutes", "\(minutes)")
    }
}
