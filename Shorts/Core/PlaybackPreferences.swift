import Foundation

/// La preferencia de formato de video, portada de sousvide
/// v0.2.1 (`EnhancementStore.formatPreference` de la app hermana,
/// misma clave y mismos valores): ordena la escalera de fuentes
/// del reproductor y pone (o quita) el tope de resolución. Es un
/// ajuste LOCAL del dispositivo, no de la cuenta.
///
/// - `auto`: la escalera normal (AirPlay → manifiesto →
///   re-resoluciones → progresivo), sin tope de resolución.
/// - `compatible`: fuerza la ruta H.264 segura — el manifiesto
///   HLS directo (sin filtrar por el relé) baja al final de la
///   escalera, tras el progresivo, y el reproductor capa a
///   1080p en el lado corto (los shorts son verticales: 1080×1920).
///   Es la salida para los shorts que no reproducen por códec.
/// - `best`: como `auto` y con el no-tope hecho explícito: la
///   variante más alta disponible manda siempre.
enum PlaybackPreferences {
    static let formatPreferenceKey = "formatPreference"

    static var formatPreference: String {
        get { UserDefaults.standard.string(forKey: formatPreferenceKey) ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: formatPreferenceKey) }
    }
}
