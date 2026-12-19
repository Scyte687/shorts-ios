import Foundation

/// El cromo auto-oculto (ítem 12): la barra de pestañas, el
/// selector de fuente y las acciones de la celda se desvanecen
/// tras ~3 s de REPRODUCCIÓN sin toques, como en TikTok.
///
/// Reglas (las de Enrique):
/// - En pausa el cromo queda SIEMPRE visible.
/// - Con el cromo oculto, el primer toque solo lo muestra (la
///   celda lo consulta antes de pausar); los gestos de doble
///   toque y el sostenido 2× funcionan también con él oculto.
/// - Al cambiar de ítem, el cromo reaparece unos segundos.
/// - Fuera de un pager (Buscar, Ajustes, la rejilla de
///   Guardados) no hay reproducción que esconder: siempre visible.
@MainActor
final class ChromeController: ObservableObject {
    @Published private(set) var visible = true

    private var hideTask: Task<Void, Never>?
    private var isPlaying = false
    private var inPager = false

    /// Cualquier interacción: enseña el cromo y rearma el fundido.
    func poke() {
        visible = true
        scheduleHide()
    }

    /// El pager visible reporta su estado de reproducción.
    func setPlaying(_ playing: Bool) {
        isPlaying = playing
        if playing {
            scheduleHide()
        } else {
            hideTask?.cancel()
            visible = true
        }
    }

    /// Dentro/fuera de un pager: fuera, el cromo manda fijo.
    func setInPager(_ value: Bool) {
        inPager = value
        if value {
            poke()
        } else {
            hideTask?.cancel()
            visible = true
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard isPlaying, inPager else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.visible = false
        }
    }
}
