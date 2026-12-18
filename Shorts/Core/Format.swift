import Foundation

/// Formatos de texto en español para duraciones, conteos y fechas.
enum Format {
    /// Segundos → "12:34" o "1:02:03".
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Conteos al estilo YouTube: "950", "12 mil", "3.4 M".
    static func count(_ value: Int?) -> String {
        guard let value else { return "" }
        if value < 1_000 { return "\(value)" }
        if value < 1_000_000 {
            return trimmed(value, divisor: 1_000) + " mil"
        }
        return trimmed(value, divisor: 1_000_000) + " M"
    }

    private static func trimmed(_ value: Int, divisor: Double) -> String {
        let scaled = Double(value) / divisor
        if scaled >= 100 {
            return String(format: "%.0f", scaled)
        }
        let text = String(format: "%.1f", scaled)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    /// "hace 3 horas", "hace 2 días"… con RelativeDateTimeFormatter en español.
    static func relative(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "es")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// «Actualizado a las 3:42 p. m.»: la hora local del dispositivo
    /// (Denver en el teléfono de Enrique) en español mexicano. Es la
    /// prueba visible de que un refresco de Inicio llegó: si la hora
    /// no cambia al actualizar, la carga no se hizo.
    static func lastUpdatedCaption(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_MX")
        formatter.dateFormat = "h:mm a"
        return "Actualizado a las \(formatter.string(from: date))"
    }

    /// Fecha ISO 8601 de la API → texto relativo.
    static func relative(isoString: String?) -> String {
        guard let isoString else { return "" }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: isoString) { return relative(date) }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: isoString) { return relative(date) }
        return ""
    }
}
